import SwiftUI

/// Separate contest navigation from the friend button so neither steals the other tap.
struct DFSActiveContestCard: View {
    let snapshot: DFSActiveContestSnapshot
    var viewModel: DFSViewModel? = nil
    var tournamentID: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var payoutCache = DFSContestPayoutCache()
    private var payout: DFSContestPayoutPosition? { snapshot.payout ?? payoutCache.value(for: snapshot.identity) }
    private var rankPosition: DFSContestRankPosition {
        .init(rank: snapshot.rank ?? payout?.rank, entryCount: snapshot.entryCount)
    }
    private var currentRR: Int? { rankPosition.rrDelta(comparison: payout) }
    private struct PayoutUpdate: Equatable {
        let identity: String
        let position: DFSContestPayoutPosition?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let viewModel, let tournamentID {
                NavigationLink {
                    DFSLiveContestView(viewModel: viewModel, expectedTournamentID: tournamentID, expectedLineupNumber: snapshot.lineupNumber)
                } label: { contestSummary }
                .buttonStyle(.plain)
                DFSContestFriendsButton(viewModel: viewModel, tournamentIDs: [tournamentID])
            } else {
                contestSummary
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(currentRR.map { $0 > 0 } == true ? DuelStyle.purple.opacity(0.3) : DuelStyle.border))
        .onChange(of: PayoutUpdate(identity: snapshot.identity, position: snapshot.payout), initial: true) { _, update in
            payoutCache.update(identity: update.identity, position: update.position)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dfs-active-contest-\(snapshot.lineupNumber)")
    }

    private var contestSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Circle().fill(snapshot.isLive ? DuelStyle.live : DuelStyle.purple).frame(width: 7, height: 7)
                        Text(snapshot.status).font(.caption2.weight(.black)).foregroundStyle(snapshot.isLive ? DuelStyle.live : DuelStyle.purple)
                        Text("· \(snapshot.format) · #\(snapshot.lineupNumber)")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.lineLimit(1).minimumScaleFactor(0.8)
                    Text(snapshot.title).font(.headline.weight(.heavy)).fontWidth(.condensed).lineLimit(2)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(snapshot.score.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.duelScore(.title2))
                    Text("FPTS").font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).padding(.top, 13)
            }
            if let game = snapshot.game { DFSGameScoreboard(summary: game) }
            ViewThatFits(in: .horizontal) {
                HStack {
                    placementSummary
                    Spacer(minLength: 6)
                    Text(snapshot.progress).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel(snapshot.progressAccessibilityLabel)
                }
                VStack(alignment: .leading, spacing: 3) {
                    placementSummary
                    Text(snapshot.progress).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel(snapshot.progressAccessibilityLabel)
                }
            }
            if !snapshot.players.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(snapshot.players) { player in playerTile(player) }
                    }
                    .padding(.vertical, 3)
                }
                .accessibilityLabel("Lineup players and fantasy points")
            }
            DFSPlacementTrack(rank: rankPosition.rank, entryCount: snapshot.entryCount, comparison: payout)
        }
        .contentShape(Rectangle())
    }

    private var rankLabel: some View {
        HStack(spacing: 4) {
            Text(rankPosition.rank.map { "#\($0.formatted())" } ?? "Rank —")
                .font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
            Text("of \(snapshot.entryCount.formatted())").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var placementSummary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { rankLabel; currentRRBadge }
            VStack(alignment: .leading, spacing: 6) { rankLabel; currentRRBadge }
        }
    }

    private var currentRRBadge: some View {
        let color = currentRR.map { ProfileResultStyle.color($0) } ?? Color.secondary
        return Text(currentRR.map { "Live \($0 == 0 ? "0" : ProfileResultStyle.signed($0)) RR" } ?? "Live RR —")
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(color.opacity(0.10), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(currentRR.map { "Current placement RR change: \(ProfileResultStyle.signed($0)) RR" } ?? "Current placement RR change unavailable")
            .accessibilityHint("Updates with your placement. Final RR is determined when the contest finishes.")
            .accessibilityIdentifier("dfs-current-rr")
    }

    private func playerTile(_ player: DFSContestPlayerPreview) -> some View {
        VStack(spacing: 3) {
            PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 30)
                .overlay(alignment: .topTrailing) {
                    if player.isMVP {
                        Image(systemName: "crown.fill").font(.system(size: 7, weight: .black))
                            .foregroundStyle(.black).padding(3).background(DuelStyle.lime, in: Circle()).offset(x: 5, y: -3)
                    } else if player.state == .live {
                        Circle().fill(.red).frame(width: 6, height: 6).overlay(Circle().stroke(Color.card, lineWidth: 1.5)).offset(x: 2, y: -1)
                    }
                }
            Text(DFSLobbyView.chipSurname(player.name))
                .font(dynamicTypeSize.isAccessibilitySize ? .caption2 : .system(size: 9, weight: .medium)).lineLimit(1)
            Text(player.points.map { String(format: "%.1f", $0) } ?? "—")
                .font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(player.isMVP ? DuelStyle.purple : .primary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(width: dynamicTypeSize.isAccessibilitySize ? 74 : 50)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(player.name), \(player.isMVP ? "MVP, score includes one point five times multiplier, " : "")\(player.points.map { String(format: "%.1f fantasy points", $0) } ?? "score updating")")
    }
}

/// Display field rank even when a complete score comparison is still loading.
/// A cached comparison must never move the marker away from the card's rank.
struct DFSPlacementTrack: View {
    let rank: Int?
    let entryCount: Int
    let comparison: DFSContestPayoutPosition?
    @Environment(\.colorScheme) private var colorScheme
    private var targetColor: Color { colorScheme == .dark ? DuelStyle.lime : Color(red: 0.12, green: 0.44, blue: 0.23) }
    private var position: DFSContestRankPosition { .init(rank: rank, entryCount: entryCount) }
    private var currentComparison: DFSContestPayoutPosition? {
        guard comparison?.rank == position.rank, comparison?.entryCount == entryCount else { return nil }
        return comparison
    }
    private var detail: String? {
        guard let comparison = currentComparison else { return nil }
        if comparison.isTiedAtLine { return "\(comparison.tieCount) entries tied at target" }
        if abs(comparison.margin) < 0.05 { return "At target score" }
        return String(format: "%.1f pts %@ target", abs(comparison.margin), comparison.margin > 0 ? "above" : "to")
    }
    private var accessibilityDescription: String {
        var text = position.rank.map { "Field position \($0) of \(entryCount)." } ?? "Field position not available yet."
        if let cutoff = position.cutoffRank { text += " Target: top \(cutoff). Last place is on the left; first place is on the right." }
        if let comparison = currentComparison {
            text += " \(detail ?? ""). Target score \(String(format: "%.1f", comparison.cutoffScore)) fantasy points."
        }
        return text
    }

    var body: some View {
        VStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label("Field position", systemImage: "chart.line.uptrend.xyaxis")
                    Spacer(minLength: 4)
                    targetLabel
                }
                VStack(alignment: .leading, spacing: 3) {
                    Label("Field position", systemImage: "chart.line.uptrend.xyaxis")
                    targetLabel
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 12)
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Color.secondary.opacity(0.18)).frame(height: 5).offset(y: 17)
                    if let fraction = position.cutoffFraction {
                        let cutoff = 6 + width * fraction
                        Capsule().fill(targetColor.opacity(0.3)).frame(width: max(5, geometry.size.width - cutoff), height: 5)
                            .offset(x: cutoff, y: 17)
                        Rectangle().fill(targetColor).frame(width: 2, height: 13).offset(x: cutoff - 1, y: 13)
                    }
                    if let fraction = position.rankFraction {
                        let mine = 6 + width * fraction
                        Circle().fill(DuelStyle.purple).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.card, lineWidth: 2)).offset(x: mine - 5, y: 14)
                        Text("YOU").font(.system(size: 8, weight: .black)).foregroundStyle(DuelStyle.purple)
                            .frame(width: 28).offset(x: min(max(0, mine - 14), max(0, geometry.size.width - 28)))
                    }
                }
            }.frame(height: 25).accessibilityHidden(true)
            HStack {
                Text("#\(entryCount.formatted())")
                Spacer(minLength: 4)
                Text("#1")
            }
            .font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
            if let comparison = currentComparison, let detail {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(detail)
                        Spacer(minLength: 4)
                        Text(String(format: "Target %.1f", comparison.cutoffScore))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(detail)
                        Text(String(format: "Target %.1f FPTS", comparison.cutoffScore))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .padding(.top, 2)
            } else if position.rank == nil {
                Text("Rank not available yet").font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(Color.chip.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("dfs-placement-track")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    @ViewBuilder private var targetLabel: some View {
        if let cutoff = position.cutoffRank {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 1).fill(targetColor).frame(width: 2, height: 10)
                Text("Top \(cutoff.formatted())")
            }.foregroundStyle(targetColor)
        }
    }
}
