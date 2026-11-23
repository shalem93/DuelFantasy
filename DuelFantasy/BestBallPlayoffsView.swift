import SwiftUI

struct BestBallPlayoffsView: View {
    @Bindable var viewModel: BestBallViewModel
    let onSelectMatchup: (BestBallMatchup) -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            if let league = viewModel.currentLeague, let bracket = viewModel.playoffSnapshot {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(bracket.isComplete ? "SEASON COMPLETE" : "ROAD TO THE TITLE", systemImage: "trophy.fill")
                            .font(.caption.weight(.heavy)).foregroundStyle(DuelStyle.lime)
                        Text("\(bracket.format.qualifiers)-team playoffs").font(.title2.weight(.heavy)).foregroundStyle(.white)
                        if let champion = bracket.finalOrder?.first {
                            Text("Champion · \(viewModel.memberName(for: champion))").font(.headline).foregroundStyle(DuelStyle.lime)
                        }
                        Text("Weeks \(bracket.regularEndWeek + 1)–\(league.totalWeeks) · Championship + third-place game")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        if bracket.format.qualifiers == 6 {
                            Text("Seeds 1 and 2 receive first-round byes.").font(.caption).foregroundStyle(.white.opacity(0.75))
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))
                    regularSeasonCard(league, bracket)
                    if !bracket.isSeeded {
                        Label("Matchups lock after every regular-season week is final. Standings determine the seeds.", systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary).profileSurface()
                    }
                    ForEach(bracket.rounds) { round in roundCard(round, bracket: bracket, league: league) }
                    BestBallSeasonAwards(fee: league.entryFee, teams: viewModel.currentMembers.count,
                                         regularAwardVersion: bracket.regularAwardVersion)
                        .profileSurface()
                    Text("Playoff ties go to the higher regular-season seed. Non-qualifiers keep their regular-season order.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(16)
            }
        }.background(DuelStyle.page)
            .pullToRefresh {
                if let id = viewModel.currentLeague?.id { await viewModel.loadLeagueDetail(leagueID: id) }
                await viewModel.refreshPlayoffPresentation(force: true)
            }
            .task(id: "\(viewModel.currentLeague?.id ?? "")|\(viewModel.currentLeague?.status ?? "")|\(scenePhase)") {
                guard scenePhase == .active else { return }
                while !Task.isCancelled, viewModel.currentLeague?.status == "active" {
                    await viewModel.refreshPlayoffPresentation()
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }

    private func regularSeasonCard(_ league: BestBallLeague, _ bracket: BestBallPlayoffSnapshot) -> some View {
        let split = bracket.regularAwardVersion >= 2
        let plan = BestBallPrizePlan(fee: league.entryFee, teams: viewModel.currentMembers.count,
                                    regularAwardVersion: bracket.regularAwardVersion)
        return VStack(alignment: .leading, spacing: 12) {
            ProfileSectionTitle(title: split ? "Regular-season awards" : "Regular-season winner", icon: "medal.fill",
                                subtitle: split ? "25% of the RR pool, split equally · Through Week \(bracket.regularEndWeek)"
                                    : "25% of the RR pool · Through Week \(bracket.regularEndWeek)")
            regularAward(title: "Standings winner", id: bracket.regularSeasonWinnerID, amount: plan.regularSeasonWinner)
            if split {
                Divider()
                regularAward(title: league.isDingersOnly ? "Most regular-season home runs" : "Most regular-season points",
                             id: bracket.regularPointsWinnerID, amount: plan.regularSeasonPoints)
                Text("One team can win both awards. Points ties go to the higher regular-season seed. Whole RR rounding may differ by 1 RR.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.profileSurface()
    }

    private func regularAward(title: String, id: String?, amount: Int) -> some View {
        HStack(spacing: 10) {
            if let id { DuelAvatar(name: viewModel.memberName(for: id), size: 38) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(id.map { viewModel.memberName(for: $0) } ?? "Decided after the regular season").font(.subheadline.weight(.semibold))
            }
            Spacer(minLength: 8)
            Text("+\(amount.formatted()) RR").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                .fixedSize(horizontal: true, vertical: false)
        }.accessibilityElement(children: .combine)
    }

    private func roundCard(_ round: BestBallPlayoffRound, bracket: BestBallPlayoffSnapshot, league: BestBallLeague) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(round.title).font(.headline)
                Spacer()
                Text(round.winnerID == nil ? round.weekLabel : "FINAL")
                    .font(.caption2.weight(.bold)).foregroundStyle(round.winnerID == nil ? .secondary : DuelStyle.purple)
            }
            if round.firstWeek != round.lastWeek {
                Text("Combined score across both weeks").font(.caption).foregroundStyle(.secondary)
            }
            team(round.member1ID, score: round.member1Score, winner: round.winnerID, round: round, bracket: bracket)
            Divider()
            team(round.member2ID, score: round.member2Score, winner: round.winnerID, round: round, bracket: bracket)
            if let a = round.member1ID, let b = round.member2ID {
                Button {
                    onSelectMatchup(.init(week: min(round.lastWeek, max(round.firstWeek, viewModel.selectedWeek)), member1ID: a, member2ID: b,
                        member1Score: round.member1Score, member2Score: round.member2Score, winnerID: round.winnerID,
                        roundTitle: round.title, scoringWeeks: round.firstWeek...round.lastWeek))
                } label: { ProfileMoreLabel(title: "View matchup") }.buttonStyle(.plain)
            }
        }.profileSurface()
    }

    private func team(_ id: String?, score: Double, winner: String?, round: BestBallPlayoffRound, bracket: BestBallPlayoffSnapshot) -> some View {
        HStack(spacing: 10) {
            let name = id.map { viewModel.memberName(for: $0) } ?? "To be decided"
            DuelAvatar(name: id == nil ? "?" : name, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(winner == id && id != nil ? .bold : .semibold))
                if let id, let seed = bracket.seeds.firstIndex(of: id) {
                    Text("Seed \(seed + 1)").font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if winner == id, id != nil { Image(systemName: "checkmark.seal.fill").foregroundStyle(DuelStyle.purple) }
            let hasScore = id != nil && viewModel.weeklyScores.contains {
                $0.memberID == id && (round.firstWeek...round.lastWeek).contains($0.week)
            }
            Text(hasScore ? score.formatted(.number.precision(.fractionLength(1))) : "—")
                .font(.title3.weight(.heavy).monospacedDigit()).foregroundStyle(id == winner && id != nil ? DuelStyle.purple : .primary)
        }.accessibilityElement(children: .combine)
    }
}

struct BestBallSeasonAwards: View {
    let fee: Int
    let teams: Int
    var playoffsEnabled = true
    var regularAwardVersion = 2
    var body: some View {
        let plan = BestBallPrizePlan(fee: fee, teams: teams, regularAwardVersion: regularAwardVersion)
        VStack(alignment: .leading, spacing: 12) {
            Label("Season RR awards", systemImage: "trophy.fill").font(.headline)
            Text("\(fee.formatted()) RR × \(teams) teams = \(plan.pool.formatted()) RR pool")
                .font(.caption).foregroundStyle(.secondary)
            if playoffsEnabled {
                award("Regular-season #1", detail: regularAwardVersion >= 2 ? "12.5% of the full pool" : "25% of the full pool", value: plan.regularSeasonWinner)
                if regularAwardVersion >= 2 {
                    award("Most regular-season points", detail: "12.5% of the full pool", value: plan.regularSeasonPoints)
                    Text("One team can win both. Whole RR rounding may differ by 1 RR.").font(.caption2).foregroundStyle(.secondary)
                }
                Divider()
                Text("Playoff finishes · Remaining 75%").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(0..<3) { index in
                    award(["1st", "2nd", "3rd"][index], detail: ["50%", "30%", "20%"][index] + " of the playoff pool", value: plan.playoffPrizes[index])
                }
            } else {
                let prizes = BestBallViewModel.legacyBestBallPrizes(fee: fee, members: teams)
                ForEach(Array(prizes.enumerated()), id: \.offset) { index, value in
                    award(["1st", "2nd", "3rd"][index], detail: "Season finish", value: value)
                }
            }
        }
    }
    private func award(_ title: String, detail: String, value: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text("+\(value.formatted()) RR").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                .fixedSize(horizontal: true, vertical: false)
        }.accessibilityElement(children: .combine)
    }
}

struct BestBallPlayoffRules: View {
    let teams: Int
    let totalWeeks: Int
    var body: some View {
        let format = BestBallPlayoffFormat(teams: teams)
        VStack(alignment: .leading, spacing: 8) {
            Text("\(format.qualifiers) championship qualifiers · Last \(format.weeks) weeks").font(.subheadline.weight(.semibold))
            Text("Regular season ends Week \(totalWeeks - format.weeks). Playoffs run Weeks \(totalWeeks - format.weeks + 1)–\(totalWeeks).")
            if format.qualifiers == 2 {
                Text("Seeds 1 and 2 play a two-week championship. Seeds 3 and 4 play a two-week third-place game.")
            } else if format.qualifiers == 6 {
                Text("Seeds 1 and 2 have first-round byes. Semifinal losers play for third place.")
            } else { Text("Four teams play semifinals, then a championship and third-place game.") }
            Text("The regular-season standings winner and points leader split 25% of the RR pool equally. One team can win both awards; whole RR rounding favors the standings winner. Points and playoff ties go to the higher regular-season seed.")
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
