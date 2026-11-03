import SwiftUI

/// A recognizable player first; salary/score stays readable beneath the portrait.
struct DFSLineupPlayerTile: View {
    let playerID: String
    let name: String
    let team: String
    let position: String
    let value: String
    var isMVP = false
    var compact = false
    var portraitPosition: String? = nil

    var body: some View {
        VStack(spacing: compact ? 3 : 5) {
            PlayerPortrait(playerID: playerID, name: name, team: team, position: portraitPosition ?? position, size: compact ? 34 : 42)
                .overlay(alignment: compact ? .topLeading : .topTrailing) {
                    if isMVP {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                            .padding(4).background(DuelStyle.lime, in: Circle()).offset(x: compact ? -5 : 5, y: -3)
                    }
                }
            Text(DFSLobbyView.chipSurname(name))
                .font(.caption2.weight(.bold)).lineLimit(1)
            Text(isMVP ? "MVP · 1.5×" : [position, team].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(isMVP ? DuelStyle.purple : .secondary)
                .lineLimit(1)
            Text(value).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: compact ? 80 : 76).padding(.vertical, compact ? 8 : 10)
        .background(isMVP ? DuelStyle.purple.opacity(0.09) : Color.chip.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isMVP ? DuelStyle.purple.opacity(0.3) : .clear))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(isMVP ? "MVP, one point five times" : position), \(team), \(value)")
    }
}

/// A self-contained live player card: the game clock and score share the
/// portrait's bounds instead of floating beneath a narrower player tile.
struct DFSCollapsedLineupPlayerCard: View {
    let playerID: String
    let name: String
    let team: String
    let position: String
    let points: Double
    let isProjected: Bool
    var isMVP = false
    let game: DFSGameSummary?
    var fallbackStatus: String? = nil
    @ScaledMetric(relativeTo: .caption) private var cardWidth = 132.0

    private var status: String {
        if let game { return [game.status, game.result].compactMap { $0 }.joined(separator: " · ") }
        let fallback = fallbackStatus?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fallback.isEmpty ? (isProjected ? "Upcoming" : "Stats pending") : fallback
    }

    private var statusColor: Color {
        if game?.isPostponed == true { return .orange }
        if game?.state == "in" { return .red }
        if game?.state == "post" { return .green }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PlayerPortrait(playerID: playerID, name: name, team: team, position: position, size: 40)
                    .overlay(alignment: .topLeading) {
                        if isMVP {
                            Image(systemName: "crown.fill").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.black).padding(4)
                                .background(DuelStyle.lime, in: Circle()).offset(x: -4, y: -4)
                        }
                    }
                VStack(alignment: .trailing, spacing: 1) {
                    Text(points, format: .number.precision(.fractionLength(1)))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(isProjected ? Color.secondary : DuelStyle.purple)
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Text(isProjected ? "PROJ" : "FPTS")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(DFSLobbyView.chipSurname(name)).font(.caption.weight(.bold)).lineLimit(1)
                Text(isMVP ? "MVP · 1.5× · \(team)" : [position, team].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(isMVP ? DuelStyle.purple : .secondary).lineLimit(1)
            }
            Divider()
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    if game?.state == "in", game?.isPostponed != true {
                        Circle().fill(statusColor).frame(width: 4, height: 4)
                    }
                    Text(status).font(.caption2.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(statusColor).frame(maxWidth: .infinity, minHeight: 24)
                .background(statusColor.opacity(0.08), in: Capsule())
                if let game, !game.awayTeam.isEmpty, !game.homeTeam.isEmpty {
                    VStack(spacing: 4) {
                        teamScore(game.awayTeam, score: game.awayScore)
                        teamScore(game.homeTeam, score: game.homeScore)
                    }
                }
            }
        }
        .padding(10).frame(width: min(cardWidth, 220), alignment: .leading)
        .background(Color.chip.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isMVP ? DuelStyle.purple.opacity(0.35) : DuelStyle.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(position), \(team)\(isMVP ? ", MVP, one point five times" : ""), \(points.formatted(.number.precision(.fractionLength(1)))) \(isProjected ? "projected fantasy points" : "fantasy points"). \(game?.scoreboard ?? ""). \(status)")
        .accessibilityIdentifier("dfs-collapsed-player-\(playerID)")
    }

    private func teamScore(_ abbreviation: String, score: Int?) -> some View {
        HStack {
            Text(abbreviation).lineLimit(1)
            Spacer(minLength: 4)
            Text(score.map(String.init) ?? "—").monospacedDigit()
        }
        .font(.caption2.weight(abbreviation == team.uppercased() ? .bold : .medium))
        .foregroundStyle(abbreviation == team.uppercased() ? .primary : .secondary)
    }
}

struct DFSScoreMetric: View {
    let title: String
    let value: String
    let detail: String
    var color: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.white.opacity(0.65))
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
