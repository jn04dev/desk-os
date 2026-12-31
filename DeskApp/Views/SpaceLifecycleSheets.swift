import DeskCore
import SwiftUI

struct CreateSpaceSheet: View {
    @Bindable var store: DeskStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var label: String = ""
    @State private var cwd: String = ""
    @State private var brief: String = ""
    @State private var model: String = "gemini-4-neon-xhigh"
    @State private var isSubmitting: Bool = false
    @State private var mode: SpaceMode = .agent

    private let modelPresets = [
        "gemini-4-neon-xhigh",
        "gemini-4-neon-high",
        "claude-opus-5-5-high",
        "gpt-5-4-codex",
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section { SpaceModePicker(mode: $mode) }

                Section("Space Identity") {
                    TextField("Space Label (e.g. WEB APP)", text: $label)
                        .textInputAutocapitalization(.characters)
                    TextField("Working Directory (optional Mac absolute path)", text: $cwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 13, design: .monospaced))
                }

                if mode == .agent {
                    Section("Lead Model") {
                        Picker("Model", selection: $model) {
                            ForEach(modelPresets, id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }
                    }

                    Section("Optional Kickoff Brief") {
                        TextEditor(text: $brief)
                            .frame(minHeight: 90)
                    }
                }
            }
            .navigationTitle("New Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("Create").fontWeight(.semibold)
                        }
                    }
                    .disabled(isSubmitting || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func submit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = switch mode {
        case .agent: await store.createSpace(label: label, cwd: cwd, brief: brief, model: model)
        case .shell: await store.createTerminal(label: label, cwd: cwd)
        }
        if ok {
            DeskHaptics.success()
            dismiss()
        } else {
            DeskHaptics.warning()
        }
    }
}

struct RenameSpaceSheet: View {
    @Bindable var store: DeskStore
    let space: Space
    @Environment(\.dismiss) private var dismiss

    @State private var label: String
    @State private var isSubmitting = false

    init(store: DeskStore, space: Space) {
        self.store = store
        self.space = space
        _label = State(initialValue: space.label)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("New Label for \(space.label)") {
                    TextField("Space Label", text: $label)
                        .textInputAutocapitalization(.characters)
                }
            }
            .navigationTitle("Rename Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            isSubmitting = true
                            defer { isSubmitting = false }
                            let ok = await store.renameSpace(space, to: label)
                            if ok {
                                DeskHaptics.success()
                                dismiss()
                            }
                        }
                    }
                    .disabled(isSubmitting || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
