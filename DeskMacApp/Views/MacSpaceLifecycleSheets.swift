import DeskCore
import SwiftUI

struct MacCreateSpaceSheet: View {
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
        VStack(alignment: .leading, spacing: 16) {
            Text("New Space")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)

            Form {
                SpaceModePicker(mode: $mode)
                TextField("Space Label (e.g. WEB APP)", text: $label)
                TextField("Working Directory (optional Mac path)", text: $cwd)
                    .font(.system(size: 12.5, design: .monospaced))
                if mode == .agent {
                    Picker("Lead Model", selection: $model) {
                        ForEach(modelPresets, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Optional Kickoff Brief")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkSecondary)
                        TextEditor(text: $brief)
                            .font(.system(size: 12.5))
                            .frame(height: 96)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task { await submit() }
                } label: {
                    if isSubmitting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Create Space")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.canvas)
    }

    private func submit() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = switch mode {
        case .agent: await store.createSpace(label: label, cwd: cwd, brief: brief, model: model)
        case .shell: await store.createTerminal(label: label, cwd: cwd)
        }
        if ok {
            dismiss()
        }
    }
}

struct MacRenameSpaceSheet: View {
    @Bindable var store: DeskStore
    let space: Space
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var label: String
    @State private var isSubmitting = false

    init(store: DeskStore, space: Space) {
        self.store = store
        self.space = space
        _label = State(initialValue: space.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename \(space.label)")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)

            TextField("Space Label", text: $label)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(palette.canvas)
    }

    private func save() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = await store.renameSpace(space, to: label)
        if ok { dismiss() }
    }
}
