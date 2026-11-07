import SwiftUI

/// Remaining lineup game time, shown independently of score and field rank.
struct DFSRemainingTimeMetric: View {
    let total: DFSTimeRemaining.Total
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double { total.fractionRemaining ?? 0 }
    private var percent: String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(total.unit == "holes" ? "HOLES LEFT" : "TIME LEFT").font(.caption2.weight(.bold)).tracking(1)
                .foregroundStyle(.white.opacity(0.65)).lineLimit(1).minimumScaleFactor(0.7)
            Text(total.label).font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.65)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(DuelStyle.lime).frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 5).padding(.vertical, 2)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: fraction)
            .accessibilityHidden(true)
            Text("\(percent) left").font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(total.accessibilityLabel), \(percent) of \(total.unit == "holes" ? "lineup holes" : "lineup game time") remaining")
        .accessibilityIdentifier("dfs-time-remaining-progress")
    }
}
