import DeskCore
import SwiftUI

/// One project on the map: a raised sheet with corner brackets, its title block, and its categories.
struct FileMapProjectView: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let node: FileMapBoard.Node
    let project: FileMapProject
    let metrics: FileMapMetrics
    let isHeld: Bool
    let isSwapTarget: Bool

    private var frame: CGFloat { (FileMapGeometry.padding * metrics.zoom).rounded() }
    private var size: CGSize {
        CGSize(width: (map.board.geometry.width * metrics.zoom).rounded(), height: (node.height * metrics.zoom).rounded())
    }
    private var isDimmed: Bool { map.hits.map { hits in !project.files.contains { hits.contains($0.id) } } ?? false }

    var body: some View {
        ZStack(alignment: .topLeading) {
            plate
            if !metrics.isTiny {
                FileMapLeads(geometry: map.board.geometry, categoryCount: project.categories.count, zoom: metrics.zoom)
                    .stroke(ink.lead, lineWidth: 1.25)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if metrics.detail == .counts {
                    counts
                } else {
                    ForEach(project.categories.indices, id: \.self) { bay in
                        let rect = metrics.bayRect(bay)
                        FileMapBayView(map: map, actions: actions, ink: ink, project: project, bay: bay, metrics: metrics)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
            hub
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(project.name)
    }

    private var plate: some View {
        Rectangle()
            .fill(isSwapTarget ? AnyShapeStyle(ink.accentSoft) : AnyShapeStyle(ink.plate))
            .overlay(Rectangle().strokeBorder(isHeld || isSwapTarget ? ink.accent : ink.rim, lineWidth: isHeld || isSwapTarget ? 2 : 1))
            .overlay(FileMapBrackets().stroke(ink.crop, lineWidth: 2).padding(-2))
            .shadow(color: ink.shadow, radius: isHeld ? 22 : 12, y: isHeld ? 16 : 9)
            .frame(width: size.width + 2 * frame, height: size.height + 2 * frame)
            .offset(x: -frame, y: -frame)
            .accessibilityHidden(true)
    }

    // MARK: - Title block

    private var hub: some View {
        let rect = metrics.hubRect(projectHeight: node.height), detail = metrics.detail
        let isSelected = map.selectedProject == project.id
        let isTarget = map.drag?.target?.project == project.id && !project.categories.contains { isOver($0) }
        return VStack(spacing: 2) {
            Text(project.name)
                .font(.system(size: metrics.isTiny ? 10.5 : (detail == .counts ? 13 : 14.5 * metrics.textScale), weight: .semibold))
                .foregroundStyle(ink.hubInk)
                .lineLimit(metrics.isTiny ? nil : 1)
                .minimumScaleFactor(metrics.isTiny ? 0.6 : 0.85)
                .multilineTextAlignment(.center)
            if detail != .counts {
                Text(subtitle)
                    .font(.system(size: 11 * metrics.textScale).monospacedDigit())
                    .foregroundStyle(ink.hubInk2)
                    .lineLimit(1)
            }
        }
        // Clear of the grip where that sits inside the title.
        .padding(.horizontal, metrics.isTiny ? 1 : (detail == .counts ? 3 : (map.board.geometry.kind == .slim ? 28 : 10)))
        .frame(width: rect.width, height: rect.height)
        .background(ink.hub, in: RoundedRectangle(cornerRadius: metrics.isTiny ? 4 : (detail == .counts ? 7 : 10), style: .continuous))
        .overlay {
            if isSelected || isTarget {
                RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ink.accent, lineWidth: 3).padding(-4)
            }
        }
        .opacity(isDimmed ? 0.45 : 1)
        .overlay(alignment: .leading) { if detail != .counts { grip } }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { open() }
        .accessibilityAction(named: FileMapCopy.moveLeft.text) { map.nudge(project.id, .left) }
        .accessibilityAction(named: FileMapCopy.moveRight.text) { map.nudge(project.id, .right) }
        .accessibilityAction(named: FileMapCopy.moveUp.text) { map.nudge(project.id, .up) }
        .accessibilityAction(named: FileMapCopy.moveDown.text) { map.nudge(project.id, .down) }
        .accessibilityAction(named: FileMapCopy.editProjectTitle.text) { map.dialog = .editProject(project.id, category: nil) }
        #if os(macOS)
        .contextMenu { menu }
        #endif
        .accessibilityIdentifier("filemap.hub.\(project.name)")
        // Its own button for VoiceOver, beside the title.
        .overlay(alignment: .topTrailing) { if map.isEditing, !metrics.isTiny { editButton } }
        .offset(x: rect.minX, y: rect.minY)
    }

    @ViewBuilder private var menu: some View {
        Button(FileMapCopy.editProjectTitle.text) { map.dialog = .editProject(project.id, category: nil) }
        if let name = project.indexName {
            Button(project.isPinned ? "Unpin Project" : "Pin Project") {
                actions.toggleProjectPin(MasterFileProject(name: name, pinned: project.isPinned))
            }
        }
    }

    private var subtitle: String {
        guard project.fileCount > 0 else { return FileMapCopy.emptyProject.text }
        let files = FileMapFormat.files(project.fileCount)
        return project.newestMs.map { "\(files), \(FileMapFormat.age(mtimeMs: $0, nowMs: map.nowMs))" } ?? files
    }

    private var spokenTitle: String {
        guard project.fileCount > 0, let newest = project.newestMs else { return "\(project.name), \(subtitle)" }
        return "\(project.name), \(FileMapFormat.files(project.fileCount)), changed \(FileMapFormat.age(mtimeMs: newest, nowMs: map.nowMs))"
    }

    /// Six dots on the left edge of the title, inside it on a phone where the title runs the full width.
    private var grip: some View {
        let isInside = map.board.geometry.kind == .slim
        return VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 3) {
                    Circle().frame(width: 2.2, height: 2.2)
                    Circle().frame(width: 2.2, height: 2.2)
                }
            }
        }
        .foregroundStyle(isInside ? ink.hubInk2 : ink.ink2)
        .frame(width: 19, height: 28)
        .background {
            if !isInside {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ink.card)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
            }
        }
        .offset(x: isInside ? 8 : -10)
        .accessibilityHidden(true)
    }

    private var editButton: some View {
        Button {
            map.dialog = .editProject(project.id, category: nil)
        } label: {
            Image(systemName: "pencil")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ink.onAccent)
                .frame(width: 28, height: 28)
                .background(ink.accent, in: Circle())
                .overlay(Circle().strokeBorder(ink.card, lineWidth: 2))
                .contentShape(Circle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .offset(x: 12, y: -12)
        .accessibilityLabel(FileMapCopy.editProjectAria.text(["project": project.name]))
    }

    private func isOver(_ category: FileMapCategory) -> Bool {
        map.drag?.target == FileMapSpot(project: project.id, category: category.id)
    }

    private func open() {
        actions.tick()
        let wasFocused = map.focusedNode?.id == project.id
        map.select(project: project.id)
        if wasFocused { map.showHome() } else { map.frame(project: project.id) }
    }

    // MARK: - Far out: how many files each category holds

    /// Drawn in one go, as dozens of projects can be in view at this zoom.
    private var counts: some View {
        let marks = project.categories.indices.map { bay -> (count: Int, isPinned: Bool, isTarget: Bool) in
            let files = project.bays[bay]
            let count = map.hits.map { hits in files.count { hits.contains($0.id) } } ?? files.count
            return (files.isEmpty ? -1 : count, files.contains { $0.item.isFilePinned }, isOver(project.categories[bay]))
        }
        return Canvas { context, _ in
            for (bay, mark) in marks.enumerated() {
                let rect = metrics.bayRect(bay), shape = Path(roundedRect: rect, cornerRadius: 6)
                if mark.count < 0 {
                    context.stroke(shape, with: .color(ink.line), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                } else {
                    context.fill(shape, with: .color(ink.card))
                    context.stroke(shape, with: .color(ink.line), lineWidth: 1)
                    let isRoomy = rect.width >= 40
                    let count = Text("\(mark.count)").font(.system(size: isRoomy ? 13 : 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(ink.ink)
                    let symbol = Text(Image(systemName: project.categories[bay].symbolName))
                        .font(.system(size: 12)).foregroundStyle(mark.isPinned ? ink.pin : ink.accentInk)
                    if isRoomy {
                        context.draw(symbol, at: CGPoint(x: rect.midX - 11, y: rect.midY))
                        context.draw(count, at: CGPoint(x: rect.midX + 11, y: rect.midY))
                    } else if rect.height >= 11 {
                        context.draw(count, at: CGPoint(x: rect.midX, y: rect.midY))
                    }
                }
                if mark.isTarget { context.stroke(shape, with: .color(ink.accent), lineWidth: 2) }
            }
        }
        .opacity(isDimmed ? 0.35 : 1)
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The lines from a project's title to its categories.
private struct FileMapLeads: Shape {
    let geometry: FileMapGeometry
    let categoryCount: Int
    let zoom: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for line in geometry.leads(categories: categoryCount) {
            path.move(to: CGPoint(x: line.from.x * zoom, y: line.from.y * zoom))
            path.addLine(to: CGPoint(x: line.to.x * zoom, y: line.to.y * zoom))
        }
        return path
    }
}

/// Heavier corners around a sheet.
private struct FileMapBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = min(18, rect.width / 4, rect.height / 4)
        var path = Path()
        for (x, dx) in [(rect.minX, arm), (rect.maxX, -arm)] {
            for (y, dy) in [(rect.minY, arm), (rect.maxY, -arm)] {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
    }
}

// MARK: - A category

/// A category of a project: its newest file with the rest stacked under it, or close up its files as cards.
struct FileMapBayView: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let project: FileMapProject
    let bay: Int
    let metrics: FileMapMetrics

    @State private var showsAll = false

    private var category: FileMapCategory { project.categories[bay] }
    private var spot: FileMapSpot { FileMapSpot(project: project.id, category: category.id) }
    private var isDraggingFile: Bool { if case .file = map.drag?.subject { true } else { false } }
    private var width: CGFloat { metrics.bayRect(bay).width }

    var body: some View {
        let files = project.bays[bay]
        let hitCount = map.hits.map { hits in files.count { hits.contains($0.id) } }
        Group {
            if files.isEmpty {
                empty
            } else if metrics.detail == .newest {
                newest(hitCount: hitCount)
            } else {
                list(hitCount: hitCount)
            }
        }
        .opacity(hitCount == 0 && !isDraggingFile ? 0.3 : 1)
        .overlay {
            if isDraggingFile {
                let isTarget = map.drag?.target == spot
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isTarget ? ink.accent.opacity(0.18) : .clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ink.accent.opacity(isTarget ? 1 : 0.6), style: StrokeStyle(lineWidth: isTarget ? 2 : 1.5, dash: isTarget ? [] : [5, 4]))
                    )
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(category.name)
    }

    private func heading(_ name: String, size: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: category.symbolName)
                .font(.system(size: size + 1))
                .foregroundStyle(ink.accentInk)
            Text(name)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(ink.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .accessibilityHidden(true)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                heading(metrics.detail == .newest ? category.label : category.name, size: metrics.detail == .newest ? 11 : 12)
                Spacer(minLength: 0)
                if map.isEditing, metrics.detail == .files { renameButton }
            }
            if isDraggingFile {
                Text(FileMapCopy.dropHere.text).font(.system(size: 11, weight: .semibold)).foregroundStyle(ink.accentInk)
            } else if map.isEditing {
                addButton(showsText: true)
            } else {
                Text("None").font(.system(size: 11)).foregroundStyle(ink.ink2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, metrics.detail == .newest && width < 124 ? 6 : 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ink.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    // MARK: Newest file

    @ViewBuilder
    private func newest(hitCount: Int?) -> some View {
        if let file = map.shownFiles(project, bay: bay, count: 1).first {
            let rest = project.bays[bay].count - 1, isHit = map.hits?.contains(file.id) == true
            let moreHits = max(0, (hitCount ?? 0) - 1), more = "+\(moreHits > 0 ? moreHits : rest)"
            VStack(alignment: .leading, spacing: 5) {
                heading(category.label, size: width < 124 ? 10 : 11)
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileMapMarked(file.name(auto: map.usesAutoNames), isHit ? map.searchWords : [], ink))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ink.ink)
                        .lineLimit(metrics.titleLines)
                        .layoutPriority(1)
                    Text(fileMapMarked(file.location.isIndex ? file.location.directory : file.location.path, isHit ? map.searchWords : [], ink))
                        .font(.system(size: 11))
                        .foregroundStyle(ink.ink2)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                HStack(spacing: 5) {
                    if !map.isEditing {
                        if file.isRecent(nowMs: map.nowMs) { FileMapNewDot(ink: ink) }
                        if file.location.isIndex, width >= 124 {
                            FileMapTag(text: file.location.base, ink: ink)
                        } else {
                            Text(FileMapFormat.shortAge(mtimeMs: file.item.mtimeMs, nowMs: map.nowMs))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(ink.ink2)
                        }
                    }
                    Spacer(minLength: 0)
                    if rest > 0 { small(false, Text(more)).hidden() }
                }
                .frame(height: 20)
            }
            .padding(.horizontal, width < 124 ? 6 : 10)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    if rest > 1 { sheet(ink.under).padding(.horizontal, 5).offset(y: 8) }
                    if rest > 0 { sheet(ink.under).padding(.horizontal, 2).offset(y: 4) }
                    sheet(ink.card).shadow(color: ink.shadow.opacity(0.6), radius: 5, y: 3)
                }
            }
            .overlay {
                let isSelected = map.selectedPath == file.id
                if isSelected || isHit {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ink.accent, lineWidth: isSelected ? 2 : 1.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if file.item.isFilePinned { FileMapPinBadge(ink: ink).offset(x: 6, y: -7) }
            }
            .modifier(FileMapFileBehavior(map: map, actions: actions, file: file))
            // Beside the card, not in it: VoiceOver reads the card as one thing.
            .overlay(alignment: .bottom) {
                HStack(spacing: 5) {
                    if map.isEditing { addButton(showsText: false) }
                    Spacer(minLength: 0)
                    if rest > 0 { moreButton(more, isOn: moreHits > 0) }
                }
                .frame(height: 20)
                .padding(.horizontal, width < 124 ? 6 : 10)
                .padding(.bottom, 7)
            }
        }
    }

    private func sheet(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
    }

    // MARK: Files as cards

    private func list(hitCount: Int?) -> some View {
        let shown = map.shownFiles(project, bay: bay, count: metrics.cardsPerBay), hidden = project.bays[bay].count - shown.count
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ink.tray)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
            HStack(spacing: 5) {
                heading(category.name, size: 12)
                Spacer(minLength: 0)
                if hidden > 0 { moreButton("+\(hidden) more", isOn: (hitCount ?? 0) > shown.count) }
                if map.isEditing {
                    addButton(showsText: false)
                    renameButton
                }
            }
            .frame(height: 20)
            .padding(.horizontal, 10)
            .padding(.top, 7)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, file in
                let rect = metrics.cardRect(index)
                FileMapCard(map: map, actions: actions, ink: ink, file: file, scale: metrics.textScale)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
    }

    // MARK: Small buttons

    private func small(_ role: Bool, _ label: some View) -> some View {
        label
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(role ? ink.onAccent : ink.accentInk)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(role ? ink.accent : ink.accentSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle().inset(by: -8))
    }

    private func moreButton(_ title: String, isOn: Bool) -> some View {
        Button { showsAll = true } label: { small(isOn, Text(title)) }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Show all \(project.bays[bay].count), \(category.name), \(project.name)")
            .popover(isPresented: $showsAll, arrowEdge: .trailing) {
                FileMapBayList(map: map, actions: actions, ink: ink, spot: spot)
                    .presentationCompactAdaptation(.popover)
            }
    }

    private func addButton(showsText: Bool) -> some View {
        Button { map.dialog = .addFiles(spot) } label: {
            small(false, HStack(spacing: 3) {
                Image(systemName: "plus")
                if showsText { Text(FileMapCopy.addFilesBtn.text) }
            })
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(FileMapCopy.addFilesAria.text(["place": map.scene.title(of: spot)]))
    }

    private var renameButton: some View {
        Button { map.dialog = .editProject(project.id, category: category.id) } label: { small(false, Image(systemName: "pencil")) }
            .buttonStyle(.plain)
            .accessibilityLabel(FileMapCopy.renameCategoryAria.text(["category": category.name]))
    }
}

/// Every file of one category, from its "+3" button.
private struct FileMapBayList: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let spot: FileMapSpot
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // Read again on every change: the files here can move away while the list is open.
        let project = map.scene.project(spot.project), bay = project?.categories.firstIndex { $0.id == spot.category }
        VStack(alignment: .leading, spacing: 8) {
            Text(map.scene.title(of: spot))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.ink2)
                .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 6) {
                    if let project, let bay {
                        ForEach(map.files(project, bay: bay)) { file in
                            FileMapCard(map: map, actions: actions, ink: ink, file: file, scale: 1, onOpen: { dismiss() })
                                .frame(height: FileMapMetrics.cardHeight)
                        }
                    }
                }
                .padding(2)
            }
        }
        .padding(10)
        .frame(width: 300)
        .frame(maxHeight: 420)
        .background(ink.card)
    }
}

// MARK: - A file

/// Opening a file from the map, by click, tap or VoiceOver.
private struct FileMapFileBehavior: ViewModifier {
    let map: FileMapStore
    let actions: FileMapActions
    let file: FileMapFile
    var onOpen: () -> Void = {}

    func body(content: Content) -> some View {
        // Not a Button: on macOS a Button takes the mouse, and the card could not be dragged.
        content
            .opacity(map.drag?.subject == .file(file.id) ? 0.35 : 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(map.selectedPath == file.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open() }
            .accessibilityAction(named: file.item.isFilePinned ? "Unpin File" : "Pin File") { actions.togglePin(file.item) }
            .accessibilityAction(named: FileMapCopy.moveBtn.text) { map.dialog = .move(file.id) }
            .accessibilityIdentifier("filemap.file.\(file.item.name)")
            #if os(macOS)
            .help(file.item.path)
            .contextMenu { FileMapFileMenu(map: map, actions: actions, file: file) }
            #endif
    }

    private func open() {
        actions.tick()
        map.select(file: file.id)
        onOpen()
        map.reveal(file.id)
        actions.open(file.item)
    }

    private var spoken: String {
        let age = FileMapFormat.age(mtimeMs: file.item.mtimeMs, nowMs: map.nowMs)
        return "\(file.name(auto: map.usesAutoNames)), \(map.scene.title(of: file.spot)), \(age)\(file.item.isFilePinned ? ", pinned" : "")"
    }
}

/// The right-click menu of a file on the map, and the long-press menu in the Index.
struct FileMapFileMenu: View {
    let map: FileMapStore
    let actions: FileMapActions
    let file: FileMapFile

    var body: some View {
        if file.item.previewable {
            Button("Open in Desk") { actions.open(file.item) }
        }
        if let reveal = actions.reveal {
            Button("Reveal in Finder") { reveal(file.item) }
        }
        Button("Copy Path") { actions.copyPath(file.item) }
        Divider()
        Button(file.item.isFilePinned ? "Unpin File" : "Pin File") { actions.togglePin(file.item) }
        Button(FileMapCopy.moveBtn.text) { map.dialog = .move(file.id) }
        if file.isMoved {
            Button(FileMapCopy.putBackBtn.text) { map.move(file.id, to: file.home) }
        }
    }
}

struct FileMapCard: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let file: FileMapFile
    let scale: Double
    var onOpen: () -> Void = {}

    @State private var isHovered = false

    var body: some View {
        let hits = map.hits, isHit = hits?.contains(file.id) == true, words = isHit ? map.searchWords : []
        let isSelected = map.selectedPath == file.id
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(fileMapMarked(file.name(auto: map.usesAutoNames), words, ink))
                        .font(.system(size: 12.5 * scale, weight: .semibold))
                        .foregroundStyle(ink.ink)
                        .lineLimit(1)
                    if file.isRecent(nowMs: map.nowMs) { FileMapNewDot(ink: ink) }
                }
                HStack(spacing: 3) {
                    Text(fileMapMarked(file.location.isIndex ? file.location.directory : file.location.path, words, ink))
                        .font(.system(size: 11 * scale))
                        .foregroundStyle(ink.ink2)
                        .lineLimit(1)
                    if file.location.isIndex { FileMapTag(text: file.location.base, ink: ink) }
                }
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .modifier(FileMapFileBehavior(map: map, actions: actions, file: file, onOpen: onOpen))
            FileMapPinButton(
                file: file, ink: ink, isFaint: !isHovered && !isSelected, isSaving: actions.isSavingPin(file.id),
                name: file.name(auto: map.usesAutoNames)
            ) { actions.togglePin(file.item) }
        }
        .background(ink.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected || isHit ? ink.accent : ink.line, lineWidth: isSelected ? 2 : (isHit ? 1.5 : 1))
        )
        .shadow(color: ink.shadow.opacity(isHovered ? 0.9 : 0.5), radius: isHovered ? 7 : 4, y: isHovered ? 4 : 2)
        .opacity(hits != nil && !isHit ? 0.34 : 1)
        .onHover { isHovered = $0 }
        .animation(FileMapMotion.press, value: isHovered)
    }
}

struct FileMapPinButton: View {
    let file: FileMapFile
    let ink: FileMapInk
    let isFaint: Bool
    let isSaving: Bool
    /// The name shown beside it.
    let name: String
    let action: () -> Void

    var body: some View {
        let isPinned = file.item.isFilePinned
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isPinned ? ink.pin : ink.ink2)
                .frame(width: Self.size, height: Self.size)
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .opacity(isPinned || !isFaint ? 1 : Self.faintOpacity)
        .disabled(isSaving)
        .padding(.trailing, 4)
        .accessibilityLabel("\(isPinned ? "Unpin" : "Pin") \(name)")
    }

    #if os(macOS)
    private static let size: CGFloat = 30
    private static let faintOpacity = 0.0
    #else
    private static let size: CGFloat = 40
    private static let faintOpacity = 0.7
    #endif
}

/// Changed in the last 48 hours.
struct FileMapNewDot: View {
    let ink: FileMapInk
    var body: some View { Circle().fill(ink.accent).frame(width: 7, height: 7).accessibilityHidden(true) }
}

struct FileMapPinBadge: View {
    let ink: FileMapInk
    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(ink.onPin)
            .frame(width: 20, height: 20)
            .background(ink.pin, in: Circle())
            .overlay(Circle().strokeBorder(ink.card, lineWidth: 1.5))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// "index.html" beside the folder that names the file.
struct FileMapTag: View {
    let text: String
    let ink: FileMapInk
    var body: some View {
        Text(text)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(ink.ink2)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
            .fixedSize()
    }
}
