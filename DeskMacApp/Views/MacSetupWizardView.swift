import AppKit
import DeskCore
import SwiftUI

/// The setup of a new Mac (JND-220): three pages, and then the guided tour. It hangs on the root and not on the
/// workspace, because it starts before this Mac is connected. Its words are in `SetupCopy`.
struct MacSetupWizardView: View {
    static let size = CGSize(width: 580, height: 580)

    let wizard: SetupWizardState
    let store: DeskStore
    let checker: MacSetupChecker
    let agents: AgentSignInChecker
    let backend: EmbeddedBackendManager

    @Environment(\.deskPalette) private var palette
    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                page
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 6)
                    .padding(.bottom, 22)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(wizard.page) // A new page starts at its top.
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(palette.canvas)
        .onAppear { wizard.didAppear() }
        .onChange(of: wizard.page) { isTitleFocused = true }
        .task(id: wizard.page) { await look() }
        // Back from Terminal or the browser: what was just installed or signed in shows by itself.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await look() }
        }
        .accessibilityIdentifier("desk.setup")
    }

    private func look() async {
        switch wizard.page {
        case .system: await checker.check()
        case .agents where !runsElsewhere: await agents.check()
        case .agents, .how: break
        }
    }

    /// The agents are on another Mac, so this one has nothing to check for them.
    private var runsElsewhere: Bool { checker.role == .remoteClient || store.remoteHubName != nil }

    // MARK: - Frame

    private var header: some View {
        HStack {
            Text(verbatim: SetupCopy.progress(wizard.page.rawValue + 1, of: SetupWizardState.Page.allCases.count))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.inkSecondary)
            Spacer()
            Button(SetupCopy.later) { wizard.later() }
                .buttonStyle(TourButtonStyle(kind: .plain))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if !wizard.isLast {
                Button(SetupCopy.skipStep) { wizard.next() }
                    .buttonStyle(TourButtonStyle(kind: .plain))
            }
            Spacer()
            if !wizard.isFirst {
                Button(SetupCopy.back) { wizard.back() }
                    .buttonStyle(TourButtonStyle(kind: .plain))
            }
            if wizard.isLast {
                Button(SetupCopy.How.startTour) { wizard.startTour() }
                    .buttonStyle(TourButtonStyle(kind: .prominent))
                    .keyboardShortcut(.defaultAction)
            } else if offersConnect {
                Button(SetupCopy.next) { wizard.next() }
                    .buttonStyle(TourButtonStyle(kind: .outlined))
            } else {
                Button(SetupCopy.next) { wizard.next() }
                    .buttonStyle(TourButtonStyle(kind: .prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 13)
        .background(palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    @ViewBuilder
    private var page: some View {
        switch wizard.page {
        case .system: systemPage
        case .agents: agentsPage
        case .how: howPage
        }
    }

    private func heading(_ title: String, _ intro: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isTitleFocused)
            Text(verbatim: intro)
                .font(.system(size: 13))
                .foregroundStyle(palette.inkSecondary)
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(palette.inkSecondary)
    }

    private func checkAgain(isChecking: Bool, _ check: @escaping () async -> Void) -> some View {
        HStack(spacing: 8) {
            Button(SetupCopy.checkAgain) { Task { await check() } }
                .buttonStyle(TourButtonStyle(kind: .plain))
                .disabled(isChecking)
            if isChecking { ProgressView().controlSize(.small).accessibilityLabel(MacSetupCopy.checking) }
        }
    }

    // MARK: - 1. This Mac

    private var offersConnect: Bool {
        wizard.page == .system && !store.isPaired && checker.report?.canConnectHere == true
    }

    private var systemPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(
                SetupCopy.System.title,
                checker.role == .hub ? SetupCopy.System.intro : SetupCopy.System.introRemote
            )
            // The agents have a page of their own.
            let report = checker.otherMacReport ?? checker.report
            let rows = report?.items.filter { $0.kind != .agents } ?? []
            if rows.isEmpty {
                note(MacSetupCopy.checking)
            } else {
                MacSetupPanel(rows) { item in
                    MacSetupItemRow(item: item, showsSteps: !(offersConnect && item.kind == .server))
                }
            }
            if store.isPaired {
                // About another Mac, its row says all there is to say.
                if !runsElsewhere, !rows.isEmpty { note(rows.allSatisfy { $0.status == .ready } ? SetupCopy.System.ready : SetupCopy.System.connected) }
            } else {
                if offersConnect { connect }
                if let problem = checker.connectProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.blocked)
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Button(SetupCopy.System.otherMac) { wizard.stepAsideForPairing() }
                        .buttonStyle(TourButtonStyle(kind: checker.role == .hub ? .plain : .prominent))
                    note(SetupCopy.System.otherMacNote)
                }
            }
            checkAgain(isChecking: checker.isChecking) { await checker.check() }
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(verbatim: SetupCopy.System.connectNote)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkPrimary)
            HStack(spacing: 10) {
                Button(SetupCopy.System.connect) {
                    Task {
                        await checker.connectThisMac(label: Host.current().localizedName ?? "Mac") {
                            try await backend.prepareToConnect(to: $0)
                        }
                    }
                }
                .buttonStyle(TourButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(checker.isConnecting)
                if checker.isConnecting {
                    ProgressView().controlSize(.small)
                    note(SetupCopy.System.connecting)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 2. Agents

    private var agentsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            if runsElsewhere {
                heading(SetupCopy.Agents.title, SetupCopy.Agents.remoteNote(store.remoteHubName))
            } else {
                heading(SetupCopy.Agents.title, SetupCopy.Agents.intro)
                MacSetupPanel(AgentCLI.allCases) { agent in
                    MacAgentSignInRow(agent: agent, state: agents.results[agent])
                }
                if agents.hasSignedInAgent { note(SetupCopy.Agents.allReady) }
                note(SetupCopy.Agents.privacy)
                checkAgain(isChecking: agents.isChecking) { await agents.check() }
            }
        }
    }

    // MARK: - 3. How Desk works

    private var howPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(SetupCopy.How.title, SetupCopy.How.intro)
            MacLeadAgentPicture()
            VStack(alignment: .leading, spacing: 11) {
                ForEach(SetupCopy.How.points, id: \.lead) { point in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: point.lead)
                            .fontWeight(.semibold)
                            .foregroundStyle(palette.inkPrimary)
                        Text(verbatim: point.text)
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .font(.system(size: 12.5))
                    .accessibilityElement(children: .combine)
                }
            }
            if !store.isPaired { note(SetupCopy.How.notConnected) }
        }
    }
}

/// Rows on one surface, with a hairline between them.
private struct MacSetupPanel<Item: Hashable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.deskPalette) private var palette

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items, id: \.self) { item in
                if item != items.first { Rectangle().fill(palette.hairline).frame(height: 1) }
                row(item)
            }
        }
        .padding(16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
    }
}

/// One agent: is it here, is it signed in, and the one command that changes that.
private struct MacAgentSignInRow: View {
    let agent: AgentCLI
    /// Nil while the first check runs.
    let state: AgentSignIn?
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true) // The line below says it in words.
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: agent.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text(verbatim: agent.maker)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    Text(verbatim: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
                .accessibilityElement(children: .combine)
                if let step {
                    Text(verbatim: step.text)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkPrimary)
                    MacSetupCommandBox(command: step.command)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var detail: String {
        switch state {
        case nil: SetupCopy.Agents.checking
        case .notInstalled: SetupCopy.Agents.notInstalled
        case .signedIn: SetupCopy.Agents.signedIn
        case .signedOut: SetupCopy.Agents.signedOut
        case .unknown: SetupCopy.Agents.unknown
        }
    }

    private var step: (text: String, command: String)? {
        switch state {
        case nil, .signedIn: nil
        case .notInstalled: (SetupCopy.Agents.installStep, agent.installCommand)
        case .signedOut, .unknown: (SetupCopy.Agents.signInStep, agent.signInCommand)
        }
    }

    private var symbol: String {
        switch state {
        case .signedIn: "checkmark.circle.fill"
        case .signedOut: "person.crop.circle.badge.exclamationmark"
        case .unknown: "questionmark.circle"
        case .notInstalled, nil: "circle.dashed"
        }
    }

    private var tint: Color {
        switch state {
        case .signedIn: palette.working
        case .signedOut: palette.waiting
        case .unknown: palette.inkSecondary
        case .notInstalled, nil: palette.inkTertiary
        }
    }
}

/// You, one lead agent, and a Space for each project. The points below say it in words.
private struct MacLeadAgentPicture: View {
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            tile("person.fill", size: 46, tint: palette.inkPrimary)
            line.frame(width: 44, height: 1.5)
            tile("sparkles", size: 58, tint: palette.accent)
            MacBranchLines()
                .stroke(palette.hairlineStrong, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 56, height: 100)
            VStack(spacing: 8) {
                ForEach(["globe", "hammer", "doc.text"], id: \.self) { symbol in
                    HStack(spacing: 8) {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 18)
                        Capsule().fill(palette.surfaceMuted).frame(width: 62, height: 6)
                        Circle().fill(palette.working).frame(width: 6, height: 6)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 1))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }

    private var line: some View { Rectangle().fill(palette.hairlineStrong) }

    private func tile(_ symbol: String, size: CGFloat, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 1))
    }
}

/// From the middle of the left edge to three rows on the right.
private struct MacBranchLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for y in [CGFloat(0.14), 0.5, 0.86] {
            let end = CGPoint(x: rect.maxX, y: rect.minY + rect.height * y)
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addCurve(
                to: end,
                control1: CGPoint(x: rect.midX, y: rect.midY),
                control2: CGPoint(x: rect.midX, y: end.y)
            )
        }
        return path
    }
}
