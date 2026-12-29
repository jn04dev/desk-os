import DeskCore
import SwiftUI

// The Help Tour of both apps (JND-201). Its words are in `HelpWizardContent`, its state in `HelpWizardState`.

private enum HelpWizardMetrics {
    #if os(macOS)
    static let title: CGFloat = 19
    static let summary: CGFloat = 13
    static let tip: CGFloat = 12.5
    static let button: CGFloat = 12.5
    static let margin: CGFloat = 28
    static let banner: CGFloat = 112
    static let buttonHeight: CGFloat = 28
    #else
    static let title: CGFloat = 23
    static let summary: CGFloat = 15.5
    static let tip: CGFloat = 14.5
    static let button: CGFloat = 15
    static let margin: CGFloat = 20
    static let banner: CGFloat = 124
    static let buttonHeight: CGFloat = 44
    #endif
}

/// Shows the tour over the workspace: by itself on the first run, and whenever `wizard` opens.
struct HelpWizardSheet: ViewModifier {
    let store: DeskStore
    let wizard: HelpWizardState
    let palette: DeskPalette

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { wizard.isPresented }, set: { if !$0 { wizard.close() } })) {
                HelpWizardView(wizard: wizard)
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }
            .onAppear {
                wizard.openOnFirstRun(
                    isPaired: store.isPaired,
                    isVoiceCallActive: store.voice.isOpen || store.voice.busyTakeoverPending
                )
            }
    }
}

struct HelpWizardView: View {
    /// Fits a 13-inch laptop with the title bar and the Dock.
    static let macSize = CGSize(width: 640, height: 592)

    let wizard: HelpWizardState
    @Environment(\.deskPalette) private var palette
    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                HelpWizardStepView(step: wizard.step, isTitleFocused: $isTitleFocused)
                    .padding(.horizontal, HelpWizardMetrics.margin)
                    .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            // A new step starts at its top.
            .id(wizard.step.id)
            footer
        }
        #if os(macOS)
        .frame(width: Self.macSize.width, height: Self.macSize.height)
        .background { arrowAndEscapeKeys }
        #endif
        .background(palette.canvas)
        .onAppear { wizard.didAppear() }
        // VoiceOver reads the new step, not the button that was pressed.
        .onChange(of: wizard.stepIndex) { isTitleFocused = true }
        .accessibilityIdentifier("desk.help-tour")
    }

    private var header: some View {
        HStack {
            Text("Step \(wizard.stepIndex + 1) of \(wizard.steps.count)")
                .font(.system(size: HelpWizardMetrics.button - 1, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.inkSecondary)
            Spacer()
            if !wizard.isLastStep {
                Button("Skip Tour") { wizard.close() }
                    .buttonStyle(HelpWizardButtonStyle(isProminent: false))
            }
        }
        .frame(height: HelpWizardMetrics.buttonHeight)
        .padding(.horizontal, HelpWizardMetrics.margin)
        .padding(.top, 12)
    }

    private var footer: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(wizard.steps.indices, id: \.self) { index in
                    Circle()
                        .fill(index == wizard.stepIndex ? palette.accent : palette.inkTertiary.opacity(0.4))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true) // The header says it in words.
            HStack {
                if !wizard.isFirstStep {
                    Button("Back") { wizard.back() }
                        .buttonStyle(HelpWizardButtonStyle(isProminent: false))
                }
                Spacer()
                Button(wizard.isLastStep ? "Done" : "Next") { wizard.next() }
                    .buttonStyle(HelpWizardButtonStyle(isProminent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, HelpWizardMetrics.margin)
        .padding(.vertical, 12)
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    #if os(macOS)
    /// Return is on Next. Esc is here and not on Skip Tour, which the last step does not have.
    private var arrowAndEscapeKeys: some View {
        ZStack {
            Button("") { wizard.back() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { wizard.stepForward() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { wizard.close() }.keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
    #endif
}

/// One step as tall as its text needs.
struct HelpWizardStepView: View {
    let step: HelpWizardStep
    let isTitleFocused: AccessibilityFocusState<Bool>.Binding
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HelpWizardBanner(step: step)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: step.title)
                    .font(.system(size: HelpWizardMetrics.title, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(isTitleFocused)
                Text(verbatim: step.summary)
                    .font(.system(size: HelpWizardMetrics.summary))
                    .foregroundStyle(palette.inkSecondary)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(step.tips, id: \.self) { tip in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: tip.lead)
                            .fontWeight(.semibold)
                            .foregroundStyle(palette.inkPrimary)
                        Text(verbatim: tip.text)
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .font(.system(size: HelpWizardMetrics.tip))
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule().fill(palette.accent.opacity(0.55)).frame(width: 3)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The symbol of the step, between symbols of the controls it is about.
private struct HelpWizardBanner: View {
    let step: HelpWizardStep
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            small(step.controlSymbols.prefix(2))
            Image(systemName: step.symbolName)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 72, height: 72)
                .background(palette.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            small(step.controlSymbols.dropFirst(2))
        }
        .frame(maxWidth: .infinity)
        .frame(height: HelpWizardMetrics.banner)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }

    private func small(_ symbols: ArraySlice<String>) -> some View {
        ForEach(symbols, id: \.self) { symbol in
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: 38, height: 38)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
    }
}

private struct HelpWizardButtonStyle: ButtonStyle {
    let isProminent: Bool
    @Environment(\.deskPalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: HelpWizardMetrics.button, weight: .semibold))
            .foregroundStyle(isProminent ? .black : palette.inkSecondary)
            .padding(.horizontal, isProminent ? 18 : 0)
            .frame(minHeight: HelpWizardMetrics.buttonHeight)
            .background(isProminent ? palette.accent : .clear, in: Capsule())
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
