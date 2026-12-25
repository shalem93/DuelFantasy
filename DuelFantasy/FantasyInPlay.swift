import SwiftUI

/// Keep the highest-ranked roster and its score together, including on ties.
struct FantasyTournamentSummary {
    let rank: Int?
    let field: Int?
    let score: String?

    init(rank: Int?, field: Int?, score: String?) {
        self.rank = rank.flatMap { $0 > 0 ? $0 : nil }
        if let rank = self.rank, let field, field >= rank, field > 1 {
            self.field = field
        } else {
            self.field = nil
        }
        self.score = score
    }

    init(rank: Int?, field: Int?, points: Double?) {
        self.init(rank: rank, field: field, score: points.map {
            "\($0.formatted(.number.precision(.fractionLength(1)))) pts"
        })
    }

    init(tournament vm: BestBallTournamentViewModel) {
        let best = vm.bestRank.flatMap { rank in vm.myStandings.first { $0.rank == rank } }
        self.init(rank: best?.rank, field: vm.standings.count, points: best?.totalPoints)
    }
}

/// A single compact list keeps the ranks in the same column. Collapsing the
/// tournaments brings leagues to the top without losing the contest links.
struct FantasyTournamentList<Rows: View>: View {
    @ViewBuilder let rows: () -> Rows
    @State private var expanded = true
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group(subviews: rows()) { children in
            let count = children.count
            if count > 0 {
                VStack(spacing: 5) {
                    Button {
                        Haptics.light()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { expanded.toggle() }
                    } label: {
                        HStack {
                            Text("IN PLAY").font(.duelDisplay(24)).foregroundStyle(.primary)
                            Spacer(minLength: 6)
                            Text(textSize.isAccessibilitySize ? count.formatted() : (count == 1 ? "1 tournament" : "\(count) tournaments"))
                                .accessibilityLabel(count == 1 ? "1 tournament" : "\(count) tournaments")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.bold()).foregroundStyle(DuelStyle.purple)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")

                    if expanded {
                        VStack(spacing: 0) {
                            ForEach(children) { child in
                                if child.id != children.first?.id {
                                    Divider().padding(.leading, textSize >= .xxLarge ? 14 : 68).padding(.trailing, 14)
                                }
                                child
                            }
                        }
                        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
                        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
                    }
                }
            }
        }
    }
}

struct FantasyTournamentRow: View {
    let title: String
    let sport: String
    let isLive: Bool
    var status: String = ""
    let summary: FantasyTournamentSummary
    var entries: Int? = nil
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                             : AnyLayout(HStackLayout(spacing: 8))
        HStack(spacing: 10) {
            if textSize < .xxLarge { FantasySportMark(sport: sport) }
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if isLive {
                            HStack(spacing: 4) {
                                Circle().frame(width: 6, height: 6)
                                Text("LIVE")
                            }.foregroundStyle(DuelStyle.live)
                        }
                        if !status.isEmpty { Text(status.uppercased()).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.82) }
                    }
                    .font(.caption2.weight(.heavy)).tracking(0.65)
                    .fixedSize(horizontal: false, vertical: true)
                    Text(title).font(.headline.weight(.heavy)).fontWidth(.condensed)
                        .fixedSize(horizontal: false, vertical: true)
                    let details = [isLive ? summary.score : nil, entries.map { $0 == 1 ? "1 entry" : "\($0) entries" }]
                        .compactMap { $0 }.joined(separator: "  ·  ")
                    if !details.isEmpty {
                        Text(details).font(.caption.weight(.medium).monospacedDigit()).lineLimit(2).minimumScaleFactor(0.85)
                            .foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isLive, let rank = summary.rank {
                    VStack(alignment: stacked ? .leading : .trailing, spacing: 0) {
                        if (entries ?? 1) > 1 {
                            Text("BEST").font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(.secondary)
                        }
                        Text("#\(rank.formatted())").font(.duelScore(.title2)).foregroundStyle(DuelStyle.purple)
                        if let field = summary.field {
                            Text("of \(field.formatted())").font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\((entries ?? 1) > 1 ? "Best rank" : "Rank") \(rank)\(summary.field.map { " of \($0)" } ?? "")")
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14).padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The ball and the color both distinguish football leagues that use the same symbol.
struct FantasySportMark: View {
    let sport: String

    private var color: Color {
        switch sport {
        case "NBA", "NCAAB", "WNBA": Color(red: 1, green: 0.56, blue: 0.18)
        case "NFL", "NHL": Color(red: 0.31, green: 0.76, blue: 1)
        case "CFB", "NCAAF": Color(red: 0.31, green: 0.90, blue: 0.69)
        case "MLB": Color(red: 1, green: 0.42, blue: 0.46)
        default: DuelStyle.lime
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
            DuelStripes().fill(.white.opacity(0.20)).frame(width: 46, height: 62).offset(x: -6)
            DuelStyle.ink.mask { DuelSportIcon(sport: sport).font(.system(size: 25, weight: .medium)) }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
    }
}

struct FantasyLeagueScorecard: View {
    let league: BestBallLeague
    let preview: LeagueMatchupPreview?
    @Environment(\.dynamicTypeSize) private var textSize

    private var weekLabel: String {
        guard league.status == "active" else { return league.status.capitalized }
        if let range = preview?.scoringWeeks, range.lowerBound != range.upperBound {
            return "Weeks \(range.lowerBound)–\(range.upperBound)"
        }
        return "Week \(preview?.week ?? league.currentWeek)"
    }

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                FantasySportMark(sport: league.sport)
                VStack(alignment: .leading, spacing: 3) {
                    Text(league.title).font(.headline.weight(.heavy)).fontWidth(.condensed)
                        .fixedSize(horizontal: false, vertical: true)
                    let fee = league.entryFee > 0 ? "\(league.entryFee) RR" : "Free"
                    Text("\(displaySportLabel(league.sport))  ·  \(weekLabel)  ·  \(fee)")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }

            if let preview, league.status == "active" {
                Divider()
                team(preview.myName, score: preview.myScore, opponent: preview.opponentScore,
                     record: preview.myRecord, standing: preview.myStanding)
                team(preview.opponentName, score: preview.opponentScore, opponent: preview.myScore,
                     record: preview.opponentRecord, standing: preview.opponentStanding)
            }
        }
        .multilineTextAlignment(.leading).padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
        .contentShape(Rectangle())
    }

    private func team(_ name: String, score: Double, opponent: Double, record: String?, standing: String?) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                  : AnyLayout(HStackLayout(spacing: 6))
        return HStack(spacing: 10) {
            DuelAvatar(name: name, size: 34)
            layout {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.bold()).lineLimit(2)
                    let details = [record, standing].compactMap { $0 }.joined(separator: "  ·  ")
                    if !details.isEmpty {
                        Text(details).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if score > opponent {
                        Image(systemName: "arrowtriangle.right.fill").font(.caption2).accessibilityLabel("Leading")
                    }
                    Text(score.formatted(.number.precision(.fractionLength(1)))).font(.duelScore(.title2))
                }.foregroundStyle(score > opponent ? DuelStyle.gain : .primary).fixedSize()
            }
        }.accessibilityElement(children: .combine)
    }
}
