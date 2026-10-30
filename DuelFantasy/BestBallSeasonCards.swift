import SwiftUI
import Charts

/// Shared NFL / NBA season-long presentation. All scores come from the tournament VM.
enum BBTSeasonStyle {
    static func positionColor(_ position: String) -> Color {
        switch position {
        case "QB": .red
        case "RB", "G": .blue
        case "WR", "F": .teal
        case "TE", "C": .orange
        default: DuelStyle.purple
        }
    }

    static func positionName(_ position: String) -> String {
        ["QB": "Quarterbacks", "RB": "Running backs", "WR": "Wide receivers", "TE": "Tight ends",
         "G": "Guards", "F": "Forwards", "C": "Centers"][position] ?? position
    }

    static func playerTotals(_ weeks: [Int: [String: Double]]) -> [String: Double] {
        var totals: [String: Double] = [:]
        for points in weeks.values {
            for (id, score) in points { totals[id, default: 0] += score }
        }
        return totals
    }

    static func featuredPicks(_ picks: [BBTPick], totals: [String: Double]) -> [BBTPick] {
        picks.sorted {
            let a = totals[$0.playerID] ?? 0, b = totals[$1.playerID] ?? 0
            if a != b { return a > b }
            if $0.price != $1.price { return $0.price > $1.price }
            return $0.playerID < $1.playerID
        }
    }
}

struct BBTSeasonMetric: View {
    let value: String
    let label: String
    var onHero = false
    var highlighted = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title2.weight(.heavy).monospacedDigit())
                .foregroundStyle(highlighted ? (onHero ? DuelStyle.lime : DuelStyle.purple) : (onHero ? .white : .primary))
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption2.weight(.medium))
                .foregroundStyle(onHero ? .white.opacity(0.65) : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct BBTSeasonHeader: View {
    let config: BBTConfig
    let status: FantasyCompetitionStatus
    let week: Int
    let fieldSize: Int
    let entryCount: Int
    let bestRank: Int?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                DuelEyebrow(text: "SEASON LONG / \(config.sport)", color: DuelStyle.lime)
                Spacer(minLength: 6)
                FantasyCompetitionBadge(status: status, onHero: true)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(config.sport) Best Ball").font(.largeTitle.weight(.black)).fontWidth(.condensed)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(config.seasonLabel).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 0)
                if !textSize.isAccessibilitySize {
                    Image(systemName: config.icon).font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8)).frame(width: 56, height: 62)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityHidden(true)
                }
            }
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                BBTSeasonMetric(value: bestRank.map { "#\($0.formatted())" } ?? "—", label: status == .settled ? "Best finish" : "Best rank", onHero: true, highlighted: true)
                BBTSeasonMetric(value: "\(entryCount)/\(config.maxEntriesPerUser)", label: "Your entries", onHero: true)
                BBTSeasonMetric(value: fieldSize > 0 ? fieldSize.formatted() : "—", label: "In the field", onHero: true)
            }
            if status == .live || status == .settled {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(status == .settled ? "Season complete" : "Week \(week) of \(config.totalWeeks)")
                        Spacer(minLength: 4)
                        Text("Best lineup auto-sets")
                    }
                    .font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.7))
                    ProgressView(value: Double(status == .settled ? config.totalWeeks : max(0, week - 1)), total: Double(config.totalWeeks))
                        .tint(DuelStyle.lime)
                        .accessibilityLabel("\(status == .settled ? config.totalWeeks : max(0, week - 1)) of \(config.totalWeeks) weeks completed")
                }
            }
        }
        .foregroundStyle(.white).padding(20)
        .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 24))
    }
}

struct BBTEntryCard: View {
    let standing: BBTStanding
    let config: BBTConfig
    let rankAvailable: Bool
    let playerTotals: [String: Double]
    var isBest = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    DuelEyebrow(text: "ENTRY \(String(format: "%02d", standing.entry.entryNumber))")
                    Text(standing.entry.entryName).font(.headline.weight(.bold))
                        .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isBest {
                    Label("Your best", systemImage: "sparkle").font(.caption2.weight(.bold))
                        .foregroundStyle(DuelStyle.purple).padding(7)
                        .background(DuelStyle.purple.opacity(0.09), in: Capsule())
                }
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary).padding(.top, 5)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                BBTSeasonMetric(value: rankAvailable ? "#\(standing.rank.formatted())" : "—", label: "Rank", highlighted: true)
                BBTSeasonMetric(value: String(format: "%.1f", standing.totalPoints), label: "Season points")
            }
            if !textSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(BBTSeasonStyle.featuredPicks(standing.entry.picks, totals: playerTotals).prefix(5)), id: \.playerID) { pick in
                        VStack(spacing: 5) {
                            PlayerPortrait(playerID: pick.playerID, name: pick.name, team: pick.team, position: pick.position, size: 42)
                            Text(pick.name.split(separator: " ").last.map(String.init) ?? pick.name)
                                .font(.system(size: 10, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                    if standing.entry.picks.count > 5 {
                        Text("+\(standing.entry.picks.count - 5)").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            .frame(width: 28, height: 42)
                    }
                }
                .accessibilityHidden(true)
            }
            HStack {
                Label("\(standing.entry.picks.count) players", systemImage: "person.3.sequence.fill")
                Spacer(minLength: 6)
                Text("$\(standing.entry.spent) / $\(config.budget) budget")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(isBest ? DuelStyle.purple.opacity(0.3) : DuelStyle.border))
        .accessibilityElement(children: .combine)
        .accessibilityHint("View full roster and weekly scoring")
    }
}

struct BBTStandingRow: View {
    let standing: BBTStanding
    var rankAvailable = true

    var body: some View {
        HStack(spacing: 10) {
            Text(rankAvailable ? standing.rank.formatted() : "—")
                .font(.caption.weight(.heavy).monospacedDigit())
                .foregroundStyle(rankAvailable && standing.rank <= 3 ? DuelStyle.ink : .secondary)
                .frame(minWidth: 34, minHeight: 38)
                .background(rankAvailable && standing.rank <= 3 ? DuelStyle.lime : Color.chip, in: RoundedRectangle(cornerRadius: 11))
            DuelAvatar(name: standing.entry.entryName, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(standing.entry.entryName).font(.subheadline.weight(.semibold))
                    .foregroundStyle(standing.entry.isCurrentUser ? DuelStyle.purple : .primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(standing.entry.isCurrentUser ? "Your entry · \(standing.entry.picks.count) players" : "\(standing.entry.picks.count) players\(standing.entry.isBot ? " · Bot" : "")")
                    .font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%.1f", standing.totalPoints)).font(.subheadline.weight(.bold).monospacedDigit())
                Text("PTS").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }.foregroundStyle(.primary)
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .background(standing.entry.isCurrentUser ? DuelStyle.purple.opacity(0.055) : .clear)
        .accessibilityElement(children: .combine)
    }
}

struct BBTSeasonRosterRow: View {
    let pick: BBTPick
    let points: Double
    let ownership: String?
    let bye: String?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 11))
        layout {
            HStack(spacing: 11) {
                PlayerPortrait(playerID: pick.playerID, name: pick.name, team: pick.team, position: pick.position, size: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(pick.name).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text([pick.position, pick.team, bye].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary)
                    if let ownership {
                        Text("\(ownership) rostered").font(.caption2.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                Text(String(format: "%.1f", points)).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.primary)
                Text("$\(pick.price) budget").font(.caption2).foregroundStyle(.secondary)
            }.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(pick.name), \(pick.position), \(pick.team)\(bye.map { ", \($0)" } ?? ""), \(String(format: "%.1f", points)) season points, \(pick.price) draft dollars\(ownership.map { ", \($0) rostered" } ?? "")")
        .accessibilityHint("View player details")
    }
}

struct BBTWeeklyScorecard: View {
    let points: [Int: Double]
    let currentWeek: Int
    let settled: Bool
    @State private var expanded = false
    private var weeks: [Int] { points.keys.sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DuelSectionHeading(title: "Week by week", subtitle: "Your best lineup’s points each week")
            Chart(weeks, id: \.self) { week in
                BarMark(x: .value("Week", "W\(week)"), y: .value("Points", points[week] ?? 0), width: .ratio(0.6))
                    .foregroundStyle(week == currentWeek && !settled ? DuelStyle.purple : DuelStyle.purple.opacity(0.45))
                    .cornerRadius(3)
                    .accessibilityLabel("Week \(week)")
                    .accessibilityValue("\(String(format: "%.1f", points[week] ?? 0)) points")
            }
            .chartXScale(domain: (1...max(1, weeks.last ?? 1)).map { "W\($0)" })
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel() } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .frame(height: 130)
            if !settled, points[currentWeek] != nil {
                Label("Week \(currentWeek) is in progress", systemImage: "circle.inset.filled")
                    .font(.caption2).foregroundStyle(DuelStyle.purple)
            }
            DisclosureGroup("Weekly scores", isExpanded: $expanded) {
                VStack(spacing: 0) {
                    ForEach(weeks, id: \.self) { week in
                        HStack {
                            Text("Week \(week)")
                            Spacer()
                            Text(String(format: "%.1f", points[week] ?? 0)).fontWeight(.bold).monospacedDigit()
                        }.font(.subheadline).padding(.vertical, 10)
                        if week != weeks.last { Divider() }
                    }
                }
            }.font(.subheadline.weight(.semibold)).tint(DuelStyle.purple)
        }
        .padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(DuelStyle.border))
    }
}
