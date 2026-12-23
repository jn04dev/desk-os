import DeskCore
import SwiftUI

/// Unmissable pinned cross-Space blocker banner displayed above the scrollable feed on every Space.
/// Allows you to confirm, choose structured options, reply, jump to the blocked Space, or open Terminal
/// from any active Space without losing your place, while keeping locked `local: true`
/// Spaces strictly fail-closed with zero leaked prompt text.
struct CrossSpaceBlockerBanner: View {
    @Bindable var store: DeskStore

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    @State private var selectedItemId: String?
    @State private var isSnippetExpanded = false
    @State private var showCustomReply = false
    @State private var customReply = ""
    /// The prompt being answered. Its card is already hidden, so the next one may be showing meanwhile.
    @State private var respondingPromptID: String?

    private var isResponding: Bool { respondingPromptID != nil }

    /// Stored chrome fact (recomputed once per snapshot, assigned only on change), not a per-read
    /// `store.snapshot` scan: Space feed updates do not re-run this banner.
    private var summary: CrossSpaceBlockerSummary {
        store.chrome.crossSpaceBlockers
    }

    private var items: [CrossSpaceBlockerItem] {
        summary.items
    }

    private var activeIndex: Int {
        guard !items.isEmpty else { return 0 }
        if let id = selectedItemId, let idx = items.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return 0
    }

    private var activeItem: CrossSpaceBlockerItem? {
        guard !items.isEmpty else { return nil }
        return items[activeIndex]
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("CrossSpaceBlockerBanner")
        if let item = activeItem {
            VStack(alignment: .leading, spacing: 8) {
                headerRow(for: item)

                switch item.kind {
                case .lockedPrivateSpace(let lockedSpace):
                    sealedPrivateBody(space: lockedSpace, isCurrentSpace: item.isCurrentSpace)
                case .prompt(let prompt):
                    promptBody(prompt: prompt, isCurrentSpace: item.isCurrentSpace)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.blocked.opacity(palette.isDark ? 0.16 : 0.10))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(palette.blocked)
                    .frame(width: 3.5)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.blocked.opacity(0.45))
                    .frame(height: 1)
            }
            .onChange(of: activeItem?.id) { _, _ in
                customReply = ""
                showCustomReply = false
                isSnippetExpanded = false
            }
            .onChange(of: store.selectedSpaceKey) { _, nextSpaceKey in
                if let nextSpaceKey,
                   let match = items.first(where: { $0.spaceKey == nextSpaceKey })
                {
                    selectedItemId = match.id
                }
            }
        }
    }

    // MARK: - Header Row

    private static let haloPulse = MotionPulse(
        restOpacity: 0,
        fromOpacity: 0.10,
        toOpacity: 0.34,
        fromScale: 0.92,
        toScale: 1.16,
        period: 1.15
    )

    private func headerRow(for item: CrossSpaceBlockerItem) -> some View {
        HStack(spacing: 6) {
            ZStack {
                // D-09: the halo pulses only while the app is visible, Reduce Motion and Low Power Mode
                // are off. Otherwise no halo is drawn (the Reduce Motion look).
                MotionDecorationView(
                    decoration: .pulsingDisc(diameter: 22, pulse: Self.haloPulse),
                    color: palette.blocked,
                    isAnimated: surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
                )
                .frame(width: 22, height: 22)
                .allowsHitTesting(false)
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.blocked)
            }
            .frame(width: 20, height: 20)

            HStack(spacing: 4) {
                Text("ACTION NEEDED")
                    .font(.system(size: 10.5, weight: .heavy))
                    .tracking(0.5)
                    .foregroundStyle(palette.blocked)
                    .fixedSize()

                Text("·")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.blocked.opacity(0.75))

                Text(item.spaceLabel)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if item.isPrivateLocal {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }
            }

            if let waitingSince = item.waitingSince {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if let elapsed = CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: waitingSince, now: context.date) {
                        Text(elapsed)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }

            Spacer(minLength: 4)

            if items.count > 1 {
                HStack(spacing: 3) {
                    Button {
                        DeskHaptics.light()
                        stepSelection(delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous blocked Space")

                    Text("\(activeIndex + 1) of \(items.count)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize()

                    Button {
                        DeskHaptics.light()
                        stepSelection(delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next blocked Space")
                }
                .padding(.horizontal, 5)
                .background(palette.surface.opacity(0.85), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.blocked.opacity(0.45), lineWidth: 1))
            } else if let prompt = item.prompt {
                Text(prompt.agent.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }

    // MARK: - Sealed Private Space Body

    private func sealedPrivateBody(space: Space, isCurrentSpace: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.inkTertiary)

            Text("Sealed on local Mac")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(2)

            Spacer(minLength: 4)

            if !isCurrentSpace {
                Button("Jump") {
                    DeskHaptics.light()
                    store.selectSpace(byKey: space.spaceKey, tab: .feed)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(palette.surfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                .buttonStyle(ScalePressButtonStyle())
            }
        }
    }

    // MARK: - Actionable Permission Prompt Body

    @ViewBuilder
    private func promptBody(prompt: PermissionPrompt, isCurrentSpace: Bool) -> some View {
        let usesStructuredOptions = store.showAgentOptionButtons && !prompt.resolvedOptions.isEmpty
        let truncated = CrossSpaceBlockerEvaluator.isSnippetTruncated(for: prompt, maxLines: 3, maxChars: 220)
        let snippet = CrossSpaceBlockerEvaluator.compactSnippet(
            for: prompt,
            maxLines: isSnippetExpanded ? 12 : 3,
            maxChars: isSnippetExpanded ? 1000 : 220
        )

        // Compact tappable prompt snippet
        Button {
            guard truncated else { return }
            DeskHaptics.light()
            withAnimation(.easeOut(duration: 0.16)) {
                isSnippetExpanded.toggle()
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(snippet)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(isSnippetExpanded ? 12 : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if truncated {
                    Text(isSnippetExpanded ? "Tap to collapse" : "Tap for full prompt")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(palette.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.blocked.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)

        // Direct one-tap action controls
        if usesStructuredOptions {
            structuredOptionButtons(prompt: prompt)

            HStack(spacing: 7) {
                if prompt.supportsOtherReply {
                    replyToggleButton
                }
                Spacer(minLength: 4)
                if !isCurrentSpace {
                    jumpButton(spaceKey: prompt.spaceKey, spaceLabel: prompt.spaceLabel)
                }
                terminalButton(prompt: prompt)
            }
        } else if prompt.kind == .approval {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        submitReply("allow_once", for: prompt)
                    } label: {
                        Text(respondingPromptID == prompt.id ? "Sending..." : "Allow Once")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(palette.working, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isResponding)

                    Button {
                        submitReply("allow_always", for: prompt)
                    } label: {
                        Text("Always")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isResponding)

                    Button {
                        submitReply("deny", for: prompt)
                    } label: {
                        Text("Deny")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.blocked)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.blocked.opacity(0.45), lineWidth: 1)
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isResponding)

                    replyToggleButton

                    if !isCurrentSpace {
                        jumpButton(spaceKey: prompt.spaceKey, spaceLabel: prompt.spaceLabel)
                    }
                    terminalButton(prompt: prompt)
                }
            }
            .opacity(isResponding ? 0.6 : 1)
        } else {
            // Input / error prompt: direct reply field + Jump + Terminal
            customReplyBar(for: prompt)
            HStack(spacing: 7) {
                Spacer(minLength: 4)
                if !isCurrentSpace {
                    jumpButton(spaceKey: prompt.spaceKey, spaceLabel: prompt.spaceLabel)
                }
                terminalButton(prompt: prompt)
            }
        }

        if showCustomReply && (usesStructuredOptions || prompt.kind == .approval) {
            customReplyBar(for: prompt)
        }
    }

    @ViewBuilder
    private func structuredOptionButtons(prompt: PermissionPrompt) -> some View {
        let options = prompt.resolvedOptions
        let list = VStack(spacing: 5) {
            ForEach(options) { option in
                Button {
                    submitOption(option, for: prompt)
                } label: {
                    HStack(spacing: 8) {
                        Text(option.key)
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(option.selected == true ? .black : palette.accent)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(
                                option.selected == true ? palette.accent : palette.accent.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )

                        Text(option.label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if respondingPromptID == prompt.id {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.inkTertiary)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                option.selected == true ? palette.accent.opacity(0.6) : palette.hairlineStrong,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(isResponding)
            }
        }
        .opacity(isResponding ? 0.6 : 1)

        if options.count > 3 {
            ScrollView {
                list
            }
            .frame(maxHeight: 116)
        } else {
            list
        }
    }

    private var replyToggleButton: some View {
        Button {
            DeskHaptics.light()
            withAnimation(.easeOut(duration: 0.16)) {
                showCustomReply.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "keyboard")
                    .font(.system(size: 11, weight: .semibold))
                Text("Reply")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(showCustomReply ? palette.accent.opacity(0.6) : palette.hairlineStrong, lineWidth: 1)
            )
        }
        .buttonStyle(ScalePressButtonStyle())
        .disabled(isResponding)
    }

    private func jumpButton(spaceKey: String, spaceLabel: String) -> some View {
        Button {
            DeskHaptics.light()
            store.selectSpace(byKey: spaceKey, tab: .feed)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("Jump")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
            )
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel("Jump to \(spaceLabel)")
    }

    private func terminalButton(prompt: PermissionPrompt) -> some View {
        Button {
            DeskHaptics.light()
            store.openTerminal(forPaneId: prompt.paneId, inSpaceKey: prompt.spaceKey)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .semibold))
                Text("Terminal")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel("Open Terminal for \(prompt.spaceLabel)")
    }

    private func customReplyBar(for prompt: PermissionPrompt) -> some View {
        let trimmed = customReply.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 7) {
            TextField("Reply to \(prompt.spaceLabel)...", text: $customReply)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                )
                .disabled(isResponding)
                .onSubmit {
                    submitCustom(for: prompt)
                }

            Button("Send") {
                submitCustom(for: prompt)
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(trimmed.isEmpty ? palette.inkTertiary : .black)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(trimmed.isEmpty ? palette.surfaceMuted : palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .buttonStyle(ScalePressButtonStyle())
            .disabled(isResponding || trimmed.isEmpty)
        }
    }

    // MARK: - Actions

    private func stepSelection(delta: Int) {
        guard items.count > 1 else { return }
        let nextIdx = (activeIndex + delta + items.count) % items.count
        selectedItemId = items[nextIdx].id
    }

    private func submitCustom(for prompt: PermissionPrompt) {
        let text = customReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isResponding, !text.isEmpty else { return }
        submitReply(text, for: prompt, clearCustomOnSuccess: true)
    }

    private func submitReply(_ text: String, for prompt: PermissionPrompt, clearCustomOnSuccess: Bool = false) {
        guard !isResponding else { return }
        respondingPromptID = prompt.id
        Task {
            let ok = await store.respondToPermission(prompt, responseText: text)
            if ok {
                DeskHaptics.success()
                if clearCustomOnSuccess {
                    customReply = ""
                    showCustomReply = false
                }
            } else {
                DeskHaptics.warning()
            }
            respondingPromptID = nil
        }
    }

    private func submitOption(_ option: PromptOption, for prompt: PermissionPrompt) {
        guard !isResponding else { return }
        respondingPromptID = prompt.id
        Task {
            let ok = await store.respondToPermissionOption(prompt, option: option)
            if ok {
                DeskHaptics.success()
            } else {
                DeskHaptics.warning()
            }
            respondingPromptID = nil
        }
    }
}
