import SwiftUI

/// Read-only. Observes the same score feed as the open leaderboard.
struct DFSOptimalLineupSheet: View {
    let viewModel: DFSViewModel
    let tournamentID: String
    @Environment(\.dismiss) private var dismiss
    @State private var lineup: DFSOptimalLineup?
    @State private var calculating = true
    @State private var inspectedPlayer: DFSPlayer?

    var body: some View {
        let input = viewModel.optimalLineupInput(for: tournamentID)
        NavigationStack {
            ZStack {
                DuelStyle.page.ignoresSafeArea()
                if let lineup, let input {
                    ScrollView {
                        VStack(spacing: 14) {
                            summary(lineup, cap: input.salaryCap)
                            VStack(spacing: 0) {
                                ForEach(lineup.picks) { pick in
                                    if pick.id != lineup.picks.first?.id {
                                        Divider().padding(.leading, 50)
                                    }
                                    Button { inspectedPlayer = pick.player } label: {
                                        playerRow(pick)
                                    }.buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
                        }.padding(16)
                    }
                } else if calculating {
                    ProgressView("Finding the best lineup…")
                } else {
                    ContentUnavailableView("Waiting for scores", systemImage: "clock",
                        description: Text("The optimal lineup will appear once enough players have scored to fill every slot under the salary cap."))
                }
            }
            .navigationTitle("Optimal lineup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(DuelStyle.purple)
        .task(id: input) {
            guard let input else {
                lineup = nil
                calculating = false
                return
            }
            calculating = true
            let result = await DFSOptimalLineup.solve(input)
            guard !Task.isCancelled else { return }
            lineup = result
            calculating = false
        }
        .sheet(item: $inspectedPlayer) { player in
            DFSPlayerDetailView(player: player, isSelected: false, showsToggle: false,
                                contestStats: viewModel.livePlayerStats[player.id]) {}
        }
    }

    private func summary(_ lineup: DFSOptimalLineup, cap: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(viewModel.tournament?.title ?? viewModel.sport, systemImage: "crown.fill")
                .font(.duelDisplay(22)).foregroundStyle(.white)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    score(lineup.points)
                    Spacer(minLength: 12)
                    salary(lineup.salary, cap: cap)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    score(lineup.points)
                    salary(lineup.salary, cap: cap)
                }
            }
            Text("Best possible lineup using points earned so far. Updates with live scores.")
                .font(.caption).foregroundStyle(.white.opacity(0.85))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DuelHeroBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func score(_ value: Double) -> some View {
        Text("\(String(format: "%.1f", value)) \(Text("FPTS").font(.caption.bold()))")
            .font(.duelScore(.largeTitle)).foregroundStyle(DuelStyle.lime)
    }

    private func salary(_ value: Int, cap: Int) -> some View {
        Text("$\(viewModel.formatSalary(value)) / $\(viewModel.formatSalary(cap))")
            .font(.subheadline.bold().monospacedDigit()).foregroundStyle(.white)
            .accessibilityLabel("Salary \(value) of \(cap)")
    }

    private func playerRow(_ pick: DFSOptimalLineup.Pick) -> some View {
        let player = pick.player
        let mvp = pick.slot == "MVP"
        let game = viewModel.gameSummary(for: player)
        return HStack(spacing: 10) {
            PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(player.name).font(.subheadline.bold())
                HStack(spacing: 5) {
                    Text(pick.slot)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(mvp ? DuelStyle.ink : DuelStyle.purple)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(mvp ? DuelStyle.lime : DuelStyle.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    Text("\(player.team) · $\(viewModel.formatSalary(pick.salary))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let game {
                    Text([game.matchup, game.statusAndScore].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.1f", pick.points))
                    .font(.duelScore(.title2)).foregroundStyle(DuelStyle.purple)
                Text(mvp ? "1.5× FPTS" : "FPTS")
                    .font(.caption2.bold()).foregroundStyle(.secondary)
            }.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens player details")
    }
}
