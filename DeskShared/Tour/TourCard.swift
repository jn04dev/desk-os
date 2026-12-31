import DeskCore
import SwiftUI

/// The text of one stop with its task and buttons. Its words are in `TourContent` and `TourCopy`.
struct TourCard: View {
    let tour: TourState
    /// The control of this stop is not on screen.
    let isHidden: Bool
    let reveal: ((TourRegion) -> Void)?
    let maxHeight: CGFloat

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var isTitleFocused: Bool
    @State private var showsTips = false
    @State private var tipsHeight: CGFloat = 0

    private var stop: TourStop { tour.stop }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                heading
                Text(verbatim: stop.body)
                    .font(.system(size: TourMetrics.text))
                    .foregroundStyle(palette.inkSecondary)
                if isHidden, let region = stop.region, let reveal { hiddenNote(region, reveal) }
                if let task = stop.task { taskRow(task) }
                if !stop.tips.isEmpty { tips }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            Rectangle().fill(palette.hairline).frame(height: 1)
            buttons
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        // On the shape and not on the card: there the text and the buttons would each cast a shadow too.
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.surface)
                .shadow(color: .black.opacity(palette.isDark ? 0.5 : 0.22), radius: 20, y: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 1))
        // A click on the card is not a click on what lies under it.
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desk.tour.card")
        .onAppear { isTitleFocused = true }
        .onChange(of: tour.index) {
            showsTips = false
            isTitleFocused = true // VoiceOver reads the new stop, not the button that was pressed.
        }
        .onChange(of: tour.isTaskDone) { _, isDone in
            if isDone, let done = stop.task?.done { AccessibilityNotification.Announcement(done).post() }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if stop.id != .finish {
                    Text(verbatim: TourCopy.progress(tour.index + 1, of: tour.stops.count - 1))
                        .font(.system(size: TourMetrics.small, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.inkSecondary)
                }
                Spacer()
                if tour.isResumed {
                    Button(TourCopy.startOver) { tour.restart() }
                        .buttonStyle(TourButtonStyle(kind: .plain))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: stop.symbolName)
                    .font(.system(size: TourMetrics.title - 1, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text(verbatim: stop.title)
                    .font(.system(size: TourMetrics.title, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isTitleFocused)
            }
        }
    }

    private func hiddenNote(_ region: TourRegion, _ reveal: @escaping (TourRegion) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: TourCopy.hiddenNote)
                .font(.system(size: TourMetrics.small))
                .foregroundStyle(palette.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(TourCopy.showIt) { reveal(region) }
                .buttonStyle(TourButtonStyle(kind: .outlined))
        }
    }

    /// What to try, and a quiet tick once it is done.
    private func taskRow(_ task: TourStop.Task) -> some View {
        let isDone = tour.isTaskDone
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "cursorarrow.click")
                .font(.system(size: TourMetrics.text, weight: .semibold))
                .foregroundStyle(isDone ? palette.working : palette.accent)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(verbatim: isDone ? task.done : task.prompt)
                .font(.system(size: TourMetrics.text, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(isDone ? palette.working.opacity(0.13) : palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isDone)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var tips: some View {
        Button {
            showsTips.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: showsTips ? TourCopy.fewerTips : TourCopy.moreTips)
                Image(systemName: "chevron.down")
                    .font(.system(size: TourMetrics.small - 3, weight: .bold))
                    .rotationEffect(.degrees(showsTips ? 180 : 0))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(TourButtonStyle(kind: .plain))
        if showsTips {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(stop.tips, id: \.self) { tip in
                        if tip != stop.tips.first { Rectangle().fill(palette.hairline).frame(height: 1) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: tip.lead)
                                .fontWeight(.semibold)
                                .foregroundStyle(palette.inkPrimary)
                            Text(verbatim: tip.text)
                                .foregroundStyle(palette.inkSecondary)
                        }
                        .font(.system(size: TourMetrics.small))
                        .accessibilityElement(children: .combine)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { tipsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // As tall as the tips, up to a limit that leaves room for the rest of the card.
            .frame(height: min(tipsHeight, TourMetrics.tipsHeight, max(80, maxHeight * 0.4)))
        }
    }

    // MARK: - Buttons

    @ViewBuilder
    private var buttons: some View {
        if stop.id == .finish {
            HStack {
                backButton
                Spacer()
                nextButton
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    endButton
                    skipButton
                    Spacer(minLength: 0)
                    backButton
                    nextButton
                }
                VStack(spacing: 2) {
                    HStack {
                        backButton
                        Spacer()
                        nextButton
                    }
                    HStack {
                        endButton
                        Spacer()
                        skipButton
                    }
                }
            }
        }
    }

    private var endButton: some View {
        Button(TourCopy.endTour) { tour.end() }
            .buttonStyle(TourButtonStyle(kind: .plain))
    }

    private var skipButton: some View {
        Button(TourCopy.skipStep) { tour.skip() }
            .buttonStyle(TourButtonStyle(kind: .plain))
    }

    @ViewBuilder
    private var backButton: some View {
        if !tour.isFirst {
            Button(TourCopy.back) { tour.back() }
                .buttonStyle(TourButtonStyle(kind: .plain))
        }
    }

    /// Lights up once the task is done. Before that it is there too, but quiet.
    private var nextButton: some View {
        Button(tour.isLast ? TourCopy.done : TourCopy.next) { tour.next() }
            .buttonStyle(TourButtonStyle(kind: stop.task == nil || tour.isTaskDone ? .prominent : .outlined))
    }
}

struct TourButtonStyle: ButtonStyle {
    enum Kind { case plain, outlined, prominent }

    let kind: Kind
    @Environment(\.deskPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: TourMetrics.small + 0.5, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(kind == .prominent ? .black : kind == .outlined ? palette.inkPrimary : palette.inkSecondary)
            .padding(.horizontal, kind == .plain ? 0 : 14)
            .frame(minHeight: TourMetrics.buttonHeight)
            .background(kind == .prominent ? palette.accent : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(kind == .outlined ? palette.hairlineStrong : .clear, lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}
