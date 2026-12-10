import SwiftUI

/// Golf scores stay distinct from fantasy points, with each round in its own
/// column. The active-round highlight describes partial strokes, not a final 18.
struct DFSGolfScorecard: View {
    let stats: DFSPlayerLiveStats
    var showsFinishBonus = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var progress: DFSGolfProgress? { stats.golfProgress }
    private var roundScores: [Int] {
        let fourRounds = [stats.fgm, stats.fga, stats.threePM, stats.threePA]
        return progress?.eventID == GrantThorntonDFS.eventID ? Array(fourRounds.prefix(GrantThorntonDFS.rounds)) : fourRounds
    }

    private var position: String? {
        let value = stats.minutes.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || ["-", "—", "999", "CUT", "WD", "DQ"].contains(value.uppercased()) ? nil : value
    }
    private var status: String { progress?.label ?? stats.gameStatus }
    private var toPar: String { stats.points == 0 ? "E" : "\(stats.points > 0 ? "+" : "")\(stats.points)" }
    private var scoreColor: Color {
        stats.points < 0
            ? Color(light: Color(red: 0.70, green: 0.12, blue: 0.20), dark: Color(red: 1, green: 0.48, blue: 0.51))
            : .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { roundStatus; Spacer(minLength: 4); remaining }
                VStack(alignment: .leading, spacing: 4) { roundStatus; remaining }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                     count: dynamicTypeSize.isAccessibilitySize ? 3 : roundScores.count + 1), spacing: 4) {
                scoreCell(label: "TO PAR", value: toPar, color: scoreColor,
                          accessibility: stats.points == 0 ? "Even par" : "\(abs(stats.points)) \(stats.points < 0 ? "under" : "over") par")
                ForEach(Array(roundScores.enumerated()), id: \.offset) { index, strokes in
                    let round = index + 1
                    let active = progress?.round == round && progress?.status == .playing
                    scoreCell(label: "R\(round)", value: strokes > 0 ? "\(strokes)" : "—",
                              color: active ? DuelStyle.purple : .primary, active: active,
                              accessibility: "Round \(round), \(strokes > 0 ? "\(strokes) strokes" : "not played")\(active ? ", through \(progress?.thru ?? 0) holes" : "")")
                }
            }
            if showsFinishBonus, stats.ftm > 0, stats.ftm < 51 {
                let bonus = Int(DFSEngine.dkPositionPoints(stats.ftm))
                if bonus > 0 {
                    Text("+\(bonus) FPTS finish bonus")
                        .font(.caption).foregroundStyle(.primary.opacity(0.65))
                }
            }
        }
    }

    private var roundStatus: some View {
        HStack(spacing: 6) {
            if let position {
                Text(position).fontWeight(.bold)
                    .accessibilityLabel("Position \(position)")
                if !status.isEmpty { Text("·").accessibilityHidden(true) }
            }
            if !status.isEmpty { Text(status) }
        }
        .font(.caption.weight(.medium)).foregroundStyle(.primary.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var remaining: some View {
        if let holes = progress?.holesRemaining, holes > 0 {
            Text("\(holes) holes left").font(.caption.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.75)).fixedSize()
                .accessibilityLabel("\(holes) tournament holes remaining")
        }
    }

    private func scoreCell(label: String, value: String, color: Color, active: Bool = false, accessibility: String) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                if active { Circle().fill(DuelStyle.purple).frame(width: 4, height: 4) }
                Text(label)
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(.primary.opacity(0.65))
            Text(value).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 6)
        .background(active ? DuelStyle.purple.opacity(0.10) : Color.chip, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? DuelStyle.purple.opacity(0.25) : .clear))
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibility)
    }
}

struct DFSGolfPlayerMetadata: View {
    let salary: Int?
    let ownership: DFSPlayerOwnership?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { salaryLabel; ownershipLabel }
            VStack(alignment: .leading, spacing: 3) { salaryLabel; ownershipLabel }
        }
        .font(.caption.monospacedDigit())
    }

    @ViewBuilder private var salaryLabel: some View {
        if let salary {
            Text(salary, format: .currency(code: "USD").precision(.fractionLength(0)))
                .foregroundStyle(.primary.opacity(0.65))
        }
    }
    @ViewBuilder private var ownershipLabel: some View {
        if let ownership {
            HStack(spacing: 3) {
                DFSOwnershipLabel(ownership: ownership)
                if ownership.mvp == nil { Text("owned") }
            }.fontWeight(.semibold).foregroundStyle(DuelStyle.purple)
        }
    }
}
