import SwiftUI

/// The same box-score presentation as the full lineup, with no edit or
/// selection actions. This receives only an already-revealed friend's pick.
struct DFSFriendLineupPlayerRow: View {
    let player: DFSFriendLineupPlayer
    let sport: String
    let hoopsStatPage: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(player.name).font(sport == "PGA" ? .body.weight(.semibold) : .subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if sport == "PGA" { DFSGolfStatusBadge(stats: player.stats) }
                    }
                    if sport == "PGA" {
                        DFSGolfPlayerMetadata(salary: player.salary, ownership: player.ownership)
                    } else {
                        metadata
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(player.points.map { String(format: "%.1f", $0) } ?? "—")
                        .font(sport == "PGA" ? .title2.weight(.bold).monospacedDigit() : .headline.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                    Text(player.isMVP ? "1.5×" : "FPTS")
                        .font(sport == "PGA" ? .caption2.weight(.semibold) : .system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }.fixedSize(horizontal: true, vertical: false)
            }
            if sport == "PGA", let stats = player.stats {
                DFSGolfScorecard(stats: stats, showsFinishBonus: true).padding(.top, 6)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if let game = player.game {
                        DFSGameScoreLine(summary: game, fontSize: 10)
                    } else if let status = player.stats?.gameStatus, !status.isEmpty {
                        Text(status).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(player.state == .final ? .green : .secondary)
                    }
                    if player.stats != nil {
                        DFSStatChipsRow(chips: player.statChips(sport: sport, page: hoopsStatPage))
                    } else {
                        Text("Stats pending").font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(.leading, 45)
            }
        }
        .padding(.vertical, sport == "PGA" ? 10 : 4)
        .accessibilityElement(children: .contain)
    }

    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { position; teamAndSalary; ownership }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) { position; teamAndSalary }
                ownership
            }
        }
    }

    @ViewBuilder private var position: some View {
        if player.isMVP || !player.position.isEmpty {
            Text(player.isMVP ? "MVP" : player.position)
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(player.isMVP ? DuelStyle.ink : DuelStyle.purple)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(player.isMVP ? DuelStyle.lime : DuelStyle.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private var teamAndSalary: some View {
        HStack(spacing: 5) {
            if !player.team.isEmpty { Text(player.team) }
            if let salary = player.salary { Text(salary, format: .currency(code: "USD").precision(.fractionLength(0))) }
        }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }

    @ViewBuilder private var ownership: some View {
        if let ownership = player.ownership {
            DFSOwnershipLabel(ownership: ownership)
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(DuelStyle.purple)
        }
    }
}
