/// The words of the File Map, written by Claude Fable 5.2 High and kept word for word (JND-178).
/// Generated from the approved prototype's `copy-fable.json` plus the native additions. `{name}` marks a value
/// that is filled in. Change a text only together with its source.
public enum FileMapCopy: String, CaseIterable, Sendable {
    case pinnedToast
    case editBtn
    case editBar
    case editToast
    case newProjectBtn
    case resetBtn
    case doneBtn
    case badStorage
    case legendDrag
    case dropHere
    case ghostIdle
    case ghostSame
    case moveBtn
    case moveTitle
    case moveNote
    case projectLabel
    case categoryLabel
    case moveSubmit
    case cancelBtn
    case putBackBtn
    case putBackToast
    case movedToast
    case movedFrom
    case undoBtn
    case undoneToast
    case emptyProject
    case newProjectTitle
    case nameLabel
    case newProjectNote
    case createBtn
    case createdToast
    case editProjectAria
    case editProjectTitle
    case sharedNote
    case addCategoryBtn
    case newCategoryField
    case categoryFieldAria
    case renameCategoryAria
    case deleteCategoryAria
    case deleteCategoryNote
    case builtInNote
    case deleteProjectBtn
    case saveBtn
    case savedToast
    case deleteTitle
    case deleteBody
    case deleteBodyEmpty
    case deleteSubmit
    case keepBtn
    case deletedToast
    case errEmpty
    case errProject
    case errCategory
    case addFilesBtn
    case addFilesAria
    case addFilesTitle
    case addFilesSearch
    case addFilesNone
    case addFilesSubmit
    case addedToast
    case resetTitle
    case resetBody
    case resetSubmit
    case resetToast
    case errShared
    case layoutBtn
    case layoutTitle
    case formatLabel
    case fmtGrid
    case fmtRow
    case fmtCol
    case ownNote
    case placeLabel
    case snapOn
    case snapOff
    case snapOnNote
    case snapOffNote
    case dragHint
    case holdHint
    case keysHint
    case orderBtn
    case orderToast
    case formatToast
    case snapOnToast
    case snapOffToast
    case projectMovedToast
    case swappedToast
    case redoBtn
    case redoneToast
    case hubHint
    case namesIndexTitle
    case namesIndexBody
    case namesNewTitle
    case namesNewBody
    case groupRecent
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case deviceNote

    public var text: String {
        switch self {
        case .pinnedToast: return "Pinned to the top of the Index"
        case .editBtn: return "Edit"
        case .editBar: return "Editing"
        case .editToast: return "Drag files or project titles, or use the buttons on the map"
        case .newProjectBtn: return "Create project"
        case .resetBtn: return "Reset"
        case .doneBtn: return "Done"
        case .badStorage: return "Your saved edits could not be read, so this is the original map."
        case .legendDrag: return "Drag a file or project title to move it"
        case .dropHere: return "Drop here"
        case .ghostIdle: return "Drag to a category"
        case .ghostSame: return "Already here"
        case .moveBtn: return "Move"
        case .moveTitle: return "Move {file}"
        case .moveNote: return "This changes the map only, and the real file stays where it is."
        case .projectLabel: return "Project"
        case .categoryLabel: return "Category"
        case .moveSubmit: return "Move file"
        case .cancelBtn: return "Cancel"
        case .putBackBtn: return "Put back"
        case .putBackToast: return "Put back in {place}"
        case .movedToast: return "Moved to {place}"
        case .movedFrom: return "Moved from"
        case .undoBtn: return "Undo"
        case .undoneToast: return "Undone"
        case .emptyProject: return "No files"
        case .newProjectTitle: return "New project"
        case .nameLabel: return "Project name"
        case .newProjectNote: return "It starts with the six standard categories. You can add more later."
        case .createBtn: return "Create project"
        case .createdToast: return "Created {name}"
        case .editProjectAria: return "Edit project {project}"
        case .editProjectTitle: return "Edit project"
        case .sharedNote: return "These six are shared. A new name shows in every project."
        case .addCategoryBtn: return "Add category"
        case .newCategoryField: return "New category name"
        case .categoryFieldAria: return "Name of category {category}"
        case .renameCategoryAria: return "Rename category {category}"
        case .deleteCategoryAria: return "Delete category {category}"
        case .deleteCategoryNote: return "When you save, {files} will go back to the original place on the map."
        case .builtInNote: return "You can rename this project but not delete it."
        case .deleteProjectBtn: return "Delete project"
        case .saveBtn: return "Save"
        case .savedToast: return "Changes saved"
        case .deleteTitle: return "Delete {name}?"
        case .deleteBody: return "No files are deleted. {files} will go back to the original place on the map."
        case .deleteBodyEmpty: return "This project has no files."
        case .deleteSubmit: return "Delete project"
        case .keepBtn: return "Keep project"
        case .deletedToast: return "Deleted {name}"
        case .errEmpty: return "Enter a name."
        case .errProject: return "Another project already has this name."
        case .errCategory: return "Another category in this project already has this name."
        case .addFilesBtn: return "Add files"
        case .addFilesAria: return "Add files to {place}"
        case .addFilesTitle: return "Add files to {category}"
        case .addFilesSearch: return "Search files"
        case .addFilesNone: return "No files match"
        case .addFilesSubmit: return "Add {files}"
        case .addedToast: return "Added {files} to {place}"
        case .resetTitle: return "Reset the whole map?"
        case .resetBody: return "This removes your new projects, categories and names, and puts moved files back. Projects go back to their first layout and order. Pins stay as they are. No files are deleted. You can undo it straight after."
        case .resetSubmit: return "Reset map"
        case .resetToast: return "Map reset"
        case .errShared: return "A category you made in {project} already has this name."
        case .layoutBtn: return "Layout"
        case .layoutTitle: return "Layout"
        case .formatLabel: return "Ready-made layouts"
        case .fmtGrid: return "Grid"
        case .fmtRow: return "Horizontal"
        case .fmtCol: return "Vertical"
        case .ownNote: return "This is your own layout. Pick one above to tidy it up."
        case .placeLabel: return "When dragging a project"
        case .snapOn: return "Grid snapping"
        case .snapOff: return "Free-floating"
        case .snapOnNote: return "A project lines up with the grid when you drop it."
        case .snapOffNote: return "A project stays where you drop it, and slides clear if it overlaps another."
        case .dragHint: return "Drag a project by its title to move it, or drop it on another project to swap them."
        case .holdHint: return "Press and hold a project's title, then drag it, or drop it on another project to swap them."
        case .keysHint: return "With a project title selected, arrow keys move it one place, and Shift with an arrow moves it a little."
        case .orderBtn: return "Restore original order"
        case .orderToast: return "Projects back in original order"
        case .formatToast: return "Tidied into {format} layout"
        case .snapOnToast: return "Grid snapping on"
        case .snapOffToast: return "Free-floating on"
        case .projectMovedToast: return "Moved {name} on the map"
        case .swappedToast: return "Swapped {a} and {b}"
        case .redoBtn: return "Redo"
        case .redoneToast: return "Redone"
        case .hubHint: return "Use the arrow keys to move this project."
        case .namesIndexTitle: return "Files called index.html"
        case .namesIndexBody: return "A file called index.html is shown under the name of its folder, because so many files share that name."
        case .namesNewTitle: return "Naming new files"
        case .namesNewBody: return "Give each new file its own name, like vg-masterplan-3.html."
        case .groupRecent: return "Recent"
        case .moveLeft: return "Move project left"
        case .moveRight: return "Move project right"
        case .moveUp: return "Move project up"
        case .moveDown: return "Move project down"
        case .deviceNote: return "Layout and edits are saved on this device only, so your Mac and iPhone can differ."
        }
    }

    /// The text with its `{key}` marks filled in.
    public func text(_ values: KeyValuePairs<String, String>) -> String {
        // One pass over the template, so a value that itself holds "{name}" is never filled in again.
        var result = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            let key = rest[rest.index(after: open)..<close]
            result += values.first { $0.key == key }?.value ?? ""
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
