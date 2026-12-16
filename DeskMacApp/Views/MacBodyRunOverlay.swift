import DeskCore
import SwiftUI

/// Debug-only "body runs per second" overlay (JND-113, roadmap item 1).
///
/// Shown only in Debug builds launched with `-DeskShowBodyRunOverlay YES`. It polls
/// `DeskBodyRunCounter.meter` once a second from its own `TimelineView`, so it never observes the
/// store and never makes another view re-run. Views opt in with `let _ = DeskBodyRunCounter.tick("Name")`
/// as the first line of `body`.
extension View {
    @ViewBuilder
    func deskBodyRunOverlay() -> some View {
        #if DEBUG
        if DeskBodyRunCounter.isOverlayEnabled {
            overlay(alignment: .bottomTrailing) {
                BodyRunRateOverlay()
                    .padding(8)
                    .allowsHitTesting(false)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct BodyRunRateOverlay: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let rates = DeskBodyRunCounter.meter.rates()
            VStack(alignment: .trailing, spacing: 2) {
                Text("body runs / s")
                    .fontWeight(.semibold)
                if rates.isEmpty {
                    Text("none")
                } else {
                    ForEach(rates.prefix(14), id: \.name) { rate in
                        Text("\(rate.name)  \(rate.perSecond)")
                    }
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white)
            .padding(6)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
#endif
