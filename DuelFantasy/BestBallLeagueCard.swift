import SwiftUI

struct BestBallLeagueCard: View {
    let league: BestBallLeague
    let preview: LeagueMatchupPreview?
    var isWinner = false
    @Environment(\.dynamicTypeSize) private var textSize

    private var accent: Color { isWinner ? Color(light: .brown, dark: DuelStyle.lime) : DuelStyle.purple }
    private var phase: String {
        let week = preview?.week ?? league.currentWeek
        if let weeks = preview?.scoringWeeks, weeks.lowerBound != weeks.upperBound { return "Finals · Weeks \(weeks.lowerBound)–\(weeks.upperBound)" }
        if league.hasPlayoffs, week > BestBallPlayoffFormat(teams: league.maxMembers).regularSeasonEnd(totalWeeks: league.totalWeeks) {
            return "Playoffs · Week \(week)"
        }
        return "Week \(week) of \(league.totalWeeks)"
    }
    private var status: String {
        if isWinner { return "Champion" }
        switch league.status {
        case "open": return "Open"
        case "drafting": return "Drafting"
        case "active": return "Active"
        default: return "Final"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isWinner ? "trophy.fill" : ProfileResultStyle.icon(league.sport))
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(accent)
                    .frame(width: 42, height: 46)
                    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(league.title).font(.headline.weight(.bold)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(league.sport == "CFB" ? "NCAAF" : league.sport) · \(league.season)\(league.isDingersOnly ? " · Dingers Only" : "")")
                        .font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(status).font(.caption2.weight(.bold)).foregroundStyle(accent)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(accent.opacity(0.09), in: Capsule())
            }
            if league.status == "active", let preview {
                VStack(spacing: 12) {
                    HStack {
                        Text(phase).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Label("Matchup", systemImage: "arrow.left.arrow.right").font(.caption2.weight(.bold)).foregroundStyle(accent)
                    }
                    let layout = textSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                    layout {
                        team(name: preview.myName, score: preview.myScore, record: preview.myRecord,
                             standing: preview.myStanding, games: preview.myGamesPlayed, mine: true)
                        if !textSize.isAccessibilitySize {
                            Text("VS").font(.system(size: 9, weight: .heavy)).foregroundStyle(.tertiary).padding(.top, 47)
                        }
                        team(name: preview.opponentName, score: preview.opponentScore, record: preview.opponentRecord,
                             standing: preview.opponentStanding, games: preview.opponentGamesPlayed, mine: false)
                    }
                    HStack {
                        Circle().fill(accent).frame(width: 5, height: 5).accessibilityHidden(true)
                        Text(matchupSummary(preview)).font(.caption2.weight(.semibold)).foregroundStyle(accent)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.bold)).foregroundStyle(accent)
                    }
                }
                .padding(13).background(DuelStyle.page, in: RoundedRectangle(cornerRadius: 16))
            } else {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(footerTitle).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        Text(footerDetail).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.subheadline.weight(.bold)).foregroundStyle(accent).padding(.top, 3)
                }.padding(.top, 3)
            }
        }
        .padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(isWinner ? accent.opacity(0.3) : DuelStyle.border))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open league, roster and standings")
    }

    private func team(name: String, score: Double, record: String?, standing: String?, games: Int, mine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                DuelAvatar(name: name, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.caption.weight(.bold)).foregroundStyle(.primary).lineLimit(2)
                    if mine { Text("Your team").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
                }
            }
            Text(String(format: "%.1f", score)).font(.title.weight(.heavy).monospacedDigit())
                .foregroundStyle(mine ? DuelStyle.purple : .primary).lineLimit(1).minimumScaleFactor(0.7)
            if let record {
                Text(games > 0 ? [record, standing].compactMap { $0 }.joined(separator: " · ") : record)
                    .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            Text("\(games) player games").font(.system(size: 10)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func matchupSummary(_ preview: LeagueMatchupPreview) -> String {
        let difference = preview.myScore - preview.opponentScore
        if difference == 0 { return "Matchup tied" }
        return String(format: difference > 0 ? "You lead by %.1f" : "You trail by %.1f", abs(difference))
    }

    private var footerTitle: String {
        switch league.status {
        case "open": "Get ready to draft"
        case "drafting": "The draft is underway"
        case "completed": isWinner ? "You won this league" : "Season complete"
        default: phase
        }
    }
    private var footerDetail: String {
        switch league.status {
        case "open", "drafting": "\(league.maxMembers) teams · \(league.rosterSize)-player rosters\(league.entryFee > 0 ? " · \(league.entryFee) RR" : "")"
        case "completed": "View final standings and team rosters"
        default: "View your roster, matchup and standings"
        }
    }
}
