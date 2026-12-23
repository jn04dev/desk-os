import DeskCore
import SwiftUI

/// Unmissable pinned cross-Space blocker banner displayed right below the top bar / metadata strip
/// across every macOS Space. Supports one-tap structured options, Allow Once/Always/Deny, inline custom
/// reply, Jump to Space, and Open Terminal.
struct MacCrossSpaceBlockerBanner: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter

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
        let _ = DeskBodyRunCounter.tick("MacCrossSpaceBlockerBanner")
        if let item = activeItem {
            VStack(alignment: .leading, spacing: 8) {
                headerRow(for: item)

                switch item.kind {
                case .lockedPrivateSpace(let lockedSpace):
                    sealedLocalBody(spaceLabel: lockedSpace.label)
                case .prompt(let prompt):
                    promptBody(prompt: prompt, isCurrentSpace: item.isCurrentSpace)
                }
            }
            .padding(.horizontal, 16)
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

    private static let haloPulse = MacMotionPulse(
        restOpacity: 0,
        fromOpacity: 0.10,
        toOpacity: 0.34,
        fromScale: 0.92,
        toScale: 1.16,
        period: 1.15
    )

    private func headerRow(for item: CrossSpaceBlockerItem) -> some View {
        HStack(spacing: 8) {
            ZStack {
                // B-09 / JND-120: the halo pulses only while the banner can be seen (app visible, not
                // behind Queue / Roadmap / Fleet or a Full Width preview), Reduce Motion and Low Power
                // Mode are off. It is a Core Animation decoration, so it never re-renders the window's
                // DisplayList; static, no halo is drawn (the Reduce Motion look). The 28 pt frame leaves
                // room for the 22 pt halo at its 1.16 peak scale.
                MacMotionDecorationView(
                    decoration: .pulsingDisc(diameter: 22, pulse: Self.haloPulse),
                    color: palette.blocked,
                    isAnimated: surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
                )
                .frame(width: 28, height: 28)
                .allowsHitTesting(false)
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.blocked)
            }
            .frame(width: 20, height: 20)

            HStack(spacing: 5) {
                Text("ACTION NEEDED")
                    .font(.system(size: 10.5, weight: .heavy))
                    .tracking(0.6)
                    .foregroundStyle(palette.blocked)
                    .fixedSize()

                Text("·")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.blocked.opacity(0.75))

                Text(item.spaceLabel)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if item.isPrivateLocal {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }
            }

            if let waitingSince = item.waitingSince {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if let elapsed = CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: waitingSince, now: context.date) {
                        Text(elapsed)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                            .fixedSize()
                    }
                }
            }

            if let prompt = item.prompt {
                Text(prompt.agent.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            Spacer(minLength: 8)

            if items.count > 1 {
                HStack(spacing: 3) {
                    Button {
                        stepSelection(delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Previous blocked Space")

                    Text("\(activeIndex + 1) of \(items.count)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize()

                    Button {
                        stepSelection(delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Next blocked Space")
                }
                .padding(.horizontal, 5)
                .background(palette.surface.opacity(0.9), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.blocked.opacity(0.45), lineWidth: 1))
            }

            if !item.isCurrentSpace {
                Button {
                    router.selectSpace(byKey: item.spaceKey, store: store, tab: .feed)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Jump")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(palette.inkPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help("Open \(item.spaceLabel)")
            }

            if let prompt = item.prompt, !item.isLocked {
                Button {
                    store.openTerminal(forPaneId: prompt.paneId, inSpaceKey: prompt.spaceKey)
                    router.destination = .space(prompt.spaceKey)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Open Terminal")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help("Open live terminal for \(prompt.spaceLabel) (\(prompt.paneId))")
            }
        }
    }

    // MARK: - Sealed Local Notice

    private func sealedLocalBody(spaceLabel: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.inkSecondary)

            Text("Sealed on local Mac — handle pending confirmation in \(spaceLabel) directly on the host Mac.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.inkSecondary)

            Spacer(minLength: 8)
        }
    }

    // MARK: - Actionable Permission Prompt Body

    @ViewBuilder
    private func promptBody(prompt: PermissionPrompt, isCurrentSpace: Bool) -> some View {
        let usesStructuredOptions = store.showAgentOptionButtons && !prompt.resolvedOptions.isEmpty
        let truncated = CrossSpaceBlockerEvaluator.isSnippetTruncated(for: prompt, maxLines: 3, maxChars: 280)
        let snippet = CrossSpaceBlockerEvaluator.compactSnippet(
            for: prompt,
            maxLines: isSnippetExpanded ? 12 : 3,
            maxChars: isSnippetExpanded ? 1200 : 280
        )

        HStack(alignment: .top, spacing: 8) {
            Text(snippet)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .lineLimit(isSnippetExpanded ? 12 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)

            if truncated {
                Button(isSnippetExpanded ? "Less" : "Full") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isSnippetExpanded.toggle()
                    }
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.blocked.opacity(0.30), lineWidth: 1)
        )

        if usesStructuredOptions {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(prompt.resolvedOptions) { option in
                            Button {
                                submitOption(option, for: prompt)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(option.key)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(option.selected == true ? .black : palette.accent)
                                        .frame(minWidth: 20, minHeight: 20)
                                        .background(
                                            option.selected == true ? palette.accent : palette.accent.opacity(0.18),
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        )

                                    Text(option.label)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5.5)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(
                                            option.selected == true ? palette.accent.opacity(0.6) : palette.hairlineStrong,
                                            lineWidth: 1
                                        )
                                )
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isResponding)
                            .help(option.description?.isEmpty == false ? "\(option.label) — \(option.description!)" : option.label)
                        }
                    }
                }

                if prompt.supportsOtherReply {
                    replyToggleButton
                }
            }
            .opacity(isResponding ? 0.6 : 1)
        } else if prompt.kind == .approval {
            HStack(spacing: 7) {
                Button {
                    submitReply("allow_once", for: prompt)
                } label: {
                    Text(respondingPromptID == prompt.id ? "Sending..." : "Allow Once")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(palette.working, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(isResponding)

                Button {
                    submitReply("allow_always", for: prompt)
                } label: {
                    Text("Always")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(isResponding)

                Button {
                    submitReply("deny", for: prompt)
                } label: {
                    Text("Deny")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.blocked)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.blocked.opacity(0.45), lineWidth: 1)
                        )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(isResponding)

                replyToggleButton

                Spacer(minLength: 0)
            }
            .opacity(isResponding ? 0.6 : 1)
        } else {
            customReplyBar(for: prompt)
        }

        if showCustomReply && (usesStructuredOptions || prompt.kind == .approval) {
            customReplyBar(for: prompt)
        }
    }

    private var replyToggleButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                showCustomReply.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "keyboard")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Reply")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(showCustomReply ? palette.accent.opacity(0.6) : palette.hairlineStrong, lineWidth: 1)
            )
        }
        .buttonStyle(MacScalePressButtonStyle())
        .disabled(isResponding)
    }

    private func customReplyBar(for prompt: PermissionPrompt) -> some View {
        let trimmed = customReply.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 8) {
            TextField("Reply to \(prompt.spaceLabel)...", text: $customReply)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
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
            .padding(.vertical, 6)
            .background(trimmed.isEmpty ? palette.surfaceMuted : palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .buttonStyle(MacScalePressButtonStyle())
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
            if ok && clearCustomOnSuccess {
                customReply = ""
                showCustomReply = false
            }
            respondingPromptID = nil
        }
    }

    private func submitOption(_ option: PromptOption, for prompt: PermissionPrompt) {
        guard !isResponding else { return }
        respondingPromptID = prompt.id
        Task {
            _ = await store.respondToPermissionOption(prompt, option: option)
            respondingPromptID = nil
        }
    }
}
