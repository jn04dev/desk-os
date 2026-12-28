import DeskCore
import SwiftUI

/// The windows for editing and moving. One window whose content follows `map.dialog`, so going from Edit
/// project to Delete project does not close and open it. The store closes it when its file or project is gone.
struct FileMapDialogWindow: View {
    let map: FileMapStore
    let ink: FileMapInk
    /// What it showed last, for the moment it takes to close.
    @State private var last: FileMapDialog?
    @State private var deleted: FileMapProject?

    var body: some View {
        Group {
            if let dialog = map.dialog ?? last { content(dialog).id(dialog.id) } else { Color.clear }
        }
        .onChange(of: map.dialog, initial: true) { _, dialog in
            guard let dialog else { return }
            last = dialog
            if case .deleteProject(let id) = dialog { deleted = map.scene.project(id) }
        }
        .foregroundStyle(ink.ink)
        .buttonStyle(FileMapButtonStyle(ink: ink, height: 38))
        .tint(ink.accent)
        #if os(macOS)
        .frame(width: 460)
        .background(ink.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationBackground(ink.card)
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder
    private func content(_ dialog: FileMapDialog) -> some View {
        switch dialog {
        case .newProject:
            FileMapProjectForm(map: map, ink: ink, project: nil, category: nil)
        case .editProject(let id, let category):
            if let project = map.scene.project(id) { FileMapProjectForm(map: map, ink: ink, project: project, category: category) }
        case .deleteProject(let id):
            if let project = map.scene.project(id) ?? deleted {
                let count = project.fileCount
                let text = count == 0 ? FileMapCopy.deleteBodyEmpty.text : FileMapCopy.deleteBody.text(["files": FileMapFormat.files(count)])
                question(
                    FileMapCopy.deleteTitle.text(["name": project.name]), text, keep: .keepBtn, submit: .deleteSubmit
                ) { map.deleteProject(id) }
            }
        case .reset:
            question(FileMapCopy.resetTitle.text, FileMapCopy.resetBody.text, keep: .cancelBtn, submit: .resetSubmit) { map.reset() }
        case .move(let path):
            if let file = map.scene.file(path) { FileMapMoveForm(map: map, ink: ink, file: file) }
        case .addFiles(let spot):
            FileMapAddFilesForm(map: map, ink: ink, spot: spot)
        }
    }

    private func question(
        _ title: String, _ text: String, keep: FileMapCopy, submit: FileMapCopy, action: @escaping () -> Void
    ) -> some View {
        FileMapForm(ink: ink, title: title) {
            Text(text).font(.system(size: 13.5)).foregroundStyle(ink.ink2).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Spacer(minLength: 0)
            Button(keep.text) { map.dialog = nil }.keyboardShortcut(.cancelAction)
            Button(submit.text) {
                map.dialog = nil
                action()
            }
            .buttonStyle(FileMapButtonStyle(ink: ink, role: .primaryDestructive, height: 38))
        }
        .presentationDetents([.medium, .large])
    }
}

/// Title, a body that scrolls when it must, and the buttons below it.
private struct FileMapForm<Content: View, Buttons: View>: View {
    let ink: FileMapInk
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            #endif
            Rectangle().fill(ink.line).frame(height: 1)
            HStack(spacing: 8) { buttons }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
    }
}

private struct FileMapField: ViewModifier {
    let ink: FileMapInk
    var isWrong = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            #if os(iOS)
            .font(.system(size: 16))
            #else
            .font(.system(size: 13.5))
            #endif
            .foregroundStyle(ink.ink)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(ink.muted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isWrong ? ink.pin : .clear, lineWidth: 2))
    }
}

private func fileMapLabel(_ text: String, _ ink: FileMapInk) -> some View {
    Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.ink2).padding(.top, 6)
}

private func fileMapNote(_ text: String, _ ink: FileMapInk) -> some View {
    Text(text).font(.system(size: 12.5)).foregroundStyle(ink.ink2).fixedSize(horizontal: false, vertical: true)
}

// MARK: - Projects and categories

private struct FileMapProjectForm: View {
    let map: FileMapStore
    let ink: FileMapInk
    let project: FileMapProject?
    /// The category whose pencil opened the window.
    let category: String?

    @State private var draft: FileMapProjectDraft
    @State private var problem: FileMapProjectDraft.Problem?
    @FocusState private var focus: FileMapProjectDraft.Field?

    init(map: FileMapStore, ink: FileMapInk, project: FileMapProject?, category: String?) {
        self.map = map
        self.ink = ink
        self.project = project
        self.category = category
        _draft = State(initialValue: project.map(FileMapProjectDraft.init) ?? FileMapProjectDraft())
    }

    var body: some View {
        FileMapForm(ink: ink, title: (project == nil ? FileMapCopy.newProjectTitle : .editProjectTitle).text) {
            fileMapLabel(FileMapCopy.nameLabel.text, ink)
            TextField(FileMapCopy.nameLabel.text, text: $draft.name)
                .modifier(FileMapField(ink: ink, isWrong: problem?.field == .name))
                .focused($focus, equals: .name)
                .onSubmit(save)
                .accessibilityIdentifier("filemap.project.name")
            message(for: .name)
            if project == nil {
                fileMapNote(FileMapCopy.newProjectNote.text, ink)
            } else {
                fileMapLabel("Categories", ink)
                fileMapNote(FileMapCopy.sharedNote.text, ink)
                ForEach($draft.rows) { $row in
                    HStack(spacing: 8) {
                        Image(systemName: row.symbolName).foregroundStyle(ink.accentInk).frame(width: 20).accessibilityHidden(true)
                        TextField(FileMapCopy.newCategoryField.text, text: $row.name)
                            .modifier(FileMapField(ink: ink, isWrong: problem?.field == .category(row.id)))
                            .focused($focus, equals: .category(row.id))
                            .onSubmit(save)
                            .accessibilityLabel(
                                row.category == nil
                                    ? FileMapCopy.newCategoryField.text
                                    : FileMapCopy.categoryFieldAria.text(["category": row.title])
                            )
                        if row.isOwn {
                            Button { draft.removeCategory(row.id) } label: { Image(systemName: "trash").font(.system(size: 13)) }
                                .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, height: 38))
                                .accessibilityLabel(FileMapCopy.deleteCategoryAria.text(["category": row.name]))
                        }
                    }
                    message(for: .category(row.id))
                }
                let homeless = draft.filesWithoutCategory(in: map.scene)
                if homeless > 0 {
                    fileMapNote(FileMapCopy.deleteCategoryNote.text(["files": FileMapFormat.files(homeless)]), ink)
                }
                Button { focus = .category(draft.addCategory()) } label: {
                    Label(FileMapCopy.addCategoryBtn.text, systemImage: "plus")
                }
                if project?.isOwn == false { fileMapNote(FileMapCopy.builtInNote.text, ink) }
            }
        } buttons: {
            if let project, project.isOwn {
                Button(FileMapCopy.deleteProjectBtn.text) { map.dialog = .deleteProject(project.id) }
                    .buttonStyle(FileMapButtonStyle(ink: ink, role: .destructive, height: 38))
            }
            Spacer(minLength: 0)
            Button(FileMapCopy.cancelBtn.text) { map.dialog = nil }.keyboardShortcut(.cancelAction)
            Button((project == nil ? FileMapCopy.createBtn : .saveBtn).text, action: save)
                .buttonStyle(FileMapButtonStyle(ink: ink, role: .primary, height: 38))
        }
        .onChange(of: draft) { problem = nil }
        .task {
            if let row = category.flatMap({ id in draft.rows.first { $0.category == id } }) {
                focus = .category(row.id)
            } else {
                focus = .name
            }
        }
    }

    @ViewBuilder
    private func message(for field: FileMapProjectDraft.Field) -> some View {
        if let problem, problem.field == field {
            Text(problem.message).font(.system(size: 12, weight: .medium)).foregroundStyle(ink.pin)
        }
    }

    private func save() {
        if let problem = draft.problem(in: map.scene) {
            self.problem = problem
            focus = problem.field
            AccessibilityNotification.Announcement(problem.message).post()
            return
        }
        map.dialog = nil
        _ = map.save(draft)
    }
}

// MARK: - Files

private struct FileMapMoveForm: View {
    let map: FileMapStore
    let ink: FileMapInk
    let file: FileMapFile

    @State private var project: String
    @State private var category: String

    init(map: FileMapStore, ink: FileMapInk, file: FileMapFile) {
        self.map = map
        self.ink = ink
        self.file = file
        _project = State(initialValue: file.spot.project)
        _category = State(initialValue: file.spot.category)
    }

    var body: some View {
        let categories = map.scene.project(project)?.categories ?? [], spot = FileMapSpot(project: project, category: category)
        FileMapForm(ink: ink, title: FileMapCopy.moveTitle.text(["file": file.name(auto: map.usesAutoNames)])) {
            fileMapNote(FileMapCopy.moveNote.text, ink)
            if file.isMoved { fileMapNote("\(FileMapCopy.movedFrom.text) \(map.scene.title(of: file.home))", ink) }
            fileMapLabel(FileMapCopy.projectLabel.text, ink)
            Picker(FileMapCopy.projectLabel.text, selection: $project) {
                ForEach(map.scene.projects) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            fileMapLabel(FileMapCopy.categoryLabel.text, ink)
            VStack(spacing: 4) {
                ForEach(categories) { option in
                    let isOn = option.id == category
                    Button { category = option.id } label: {
                        HStack(spacing: 9) {
                            Image(systemName: option.symbolName).frame(width: 20)
                            Text(option.name)
                            Spacer(minLength: 0)
                            if isOn { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
                        }
                    }
                    .buttonStyle(FileMapButtonStyle(ink: ink, isOn: isOn, height: 36))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        } buttons: {
            if file.isMoved {
                Button(FileMapCopy.putBackBtn.text) { move(to: file.home) }
            }
            Spacer(minLength: 0)
            Button(FileMapCopy.cancelBtn.text) { map.dialog = nil }.keyboardShortcut(.cancelAction)
            Button(FileMapCopy.moveSubmit.text) { move(to: spot) }
                .buttonStyle(FileMapButtonStyle(ink: ink, role: .primary, height: 38))
                .keyboardShortcut(.defaultAction)
                .disabled(spot == file.spot)
        }
        .onChange(of: project) {
            // Another project may not have this category.
            if !(map.scene.project(project)?.categories.contains { $0.id == category } ?? false) { category = file.home.category }
        }
    }

    private func move(to spot: FileMapSpot) {
        map.dialog = nil
        map.move(file.id, to: spot)
    }
}

private struct FileMapAddFilesForm: View {
    let map: FileMapStore
    let ink: FileMapInk
    let spot: FileMapSpot

    @State private var search = ""
    @State private var chosen: Set<String> = []

    var body: some View {
        let found = matches
        VStack(alignment: .leading, spacing: 0) {
            Text(FileMapCopy.addFilesTitle.text(["category": map.scene.title(of: spot)]))
                .font(.system(size: 17, weight: .semibold))
                .padding([.horizontal, .top], 20)
                .accessibilityAddTraits(.isHeader)
            fileMapNote(FileMapCopy.moveNote.text, ink).padding(.horizontal, 20).padding(.top, 6)
            TextField(FileMapCopy.addFilesSearch.text, text: $search)
                .modifier(FileMapField(ink: ink))
                .autocorrectionDisabled()
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            ScrollView {
                LazyVStack(spacing: 2) {
                    if found.isEmpty { fileMapNote(FileMapCopy.addFilesNone.text, ink).padding(.vertical, 16) }
                    ForEach(found) { file in
                        let isOn = chosen.contains(file.id)
                        Button { if isOn { chosen.remove(file.id) } else { chosen.insert(file.id) } } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 16))
                                    .foregroundStyle(isOn ? ink.accent : ink.ink2)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(file.name(auto: map.usesAutoNames)).font(.system(size: 13, weight: .semibold))
                                    Text(map.scene.title(of: file.spot)).font(.system(size: 11.5)).foregroundStyle(ink.ink2)
                                }
                                .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
            }
            #if os(macOS)
            .frame(height: 320)
            #endif
            Rectangle().fill(ink.line).frame(height: 1)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(FileMapCopy.cancelBtn.text) { map.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(FileMapCopy.addFilesSubmit.text(["files": FileMapFormat.files(chosen.count)])) {
                    map.dialog = nil
                    map.add(chosen, to: spot)
                }
                .buttonStyle(FileMapButtonStyle(ink: ink, role: .primary, height: 38))
                .disabled(chosen.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    /// Files of other places, newest first. What is ticked stays in the list.
    private var matches: [FileMapFile] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return map.scene.files
            .filter { file in
                guard file.spot != spot else { return false }
                if chosen.contains(file.id) { return true }
                let text = "\(file.name(auto: map.usesAutoNames)) \(file.location.path) \(map.scene.title(of: file.spot))"
                return words.allSatisfy { text.localizedStandardContains($0) }
            }
            .sorted { $0.item.mtimeMs > $1.item.mtimeMs }
    }
}
