import SwiftUI

struct DFSFriendLineupSlot: Identifiable {
    let id: Int
    /// Unstarted picks are redacted before presentation, including accessibility.
    let player: DFSContestPlayerPreview?
}

extension DFSViewModel {
    func friendLineupSlots(_ entry: DFSEntryRecord, now: Date = Date()) -> [DFSFriendLineupSlot] {
        let tournament = tournaments.first { $0.id == entry.tournamentID }
        let pool = Dictionary(((tournament?.gameID.flatMap { singleGamePlayers[$0] } ?? []) + players)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentScores = livePointsBelongToSlate(ofParentTournamentID: entry.tournamentID)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return entry.lineupPlayerIDs.enumerated().map { index, id in
            let player = pool[id]
            let gameID = player?.gameID ?? tournament?.gameID
            let game = slateGames.first { $0.id == gameID }
            let day = Self.embeddedSlateDay(from: entry.tournamentID)
            let gameMatchesSlate = game.map { game in day.map { calendar.isDate(game.startTime.addingTimeInterval(-4 * 3600), inSameDayAs: $0) } ?? false } ?? false
            let state = gameMatchesSlate ? (gameID.flatMap { liveGameInfo[$0]?.state } ?? game?.state) : nil
            let gameStarted = gameMatchesSlate && (state == "in" || state == "post" || game.map { now >= $0.startTime } == true)
            // Golf/fight cards lock together; team sports preserve per-game
            // late-swap privacy even if a different contest is selected in the VM.
            let eventLocked = tournament.map { ["UFC", "PGA", "NASCAR"].contains($0.league.uppercased()) && now >= lockTimeForTournament($0) } ?? false
            guard tournament != nil, gameStarted || eventLocked else { return .init(id: index, player: nil) }
            let mvp = tournament?.isSingleGame == true && index == 0
            let savedName = entry.lineupPlayerNames.flatMap { index < $0.count ? $0[index] : nil }
            let points = currentScores ? livePlayerPoints[id].map { $0 * (mvp ? 1.5 : 1) } : nil
            return .init(id: index, player: .init(id: id, name: player?.name ?? savedName ?? decodedStubName(for: id) ?? "Player",
                team: player?.team ?? "", position: player?.position ?? "", points: points, isMVP: mvp,
                state: state == "post" ? .final : state == "in" ? .live : .unknown))
        }
    }
}

/// A read-only preview: opening a friend's entry never changes the selected
/// tournament/lineup or enters the lineup builder.
struct DFSFriendLineupsPanel: View {
    let viewModel: DFSViewModel
    let friend: DFSContestFriend
    let tournamentIDs: [String]
    let showLineups: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var entries: [DFSEntryRecord] = []
    @State private var loaded = false
    @State private var error: String?

    private var loadKey: String {
        "\(viewModel.userID ?? ""):\(friend.id):\(tournamentIDs.sorted().joined(separator: ",")):\(showLineups):\(viewModel.accessToken != nil)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                DuelAvatar(name: friend.name, size: 36, url: friend.avatarURL)
                VStack(alignment: .leading, spacing: 3) {
                    Text(friend.name).font(.headline)
                    Text("\(friend.entries) \(friend.entries == 1 ? "lineup" : "lineups") entered")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DuelStyle.purple)
            }
            if showLineups {
                if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Try again") { Task { await refresh() } }.font(.caption.weight(.bold))
                }
                if !loaded && error == nil {
                    ProgressView("Loading lineup…").font(.caption).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                if loaded && entries.isEmpty {
                    Text("No submitted lineups remain in this contest.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    lineup(entry)
                }
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
        .task(id: loadKey) {
            entries = []; loaded = false; error = nil
            guard showLineups else { return }
            await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if scenePhase == .active { await refresh() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && showLineups { Task { await refresh() } }
        }
    }

    private func lineup(_ entry: DFSEntryRecord) -> some View {
        let slots = viewModel.friendLineupSlots(entry)
        let total: Double? = !slots.isEmpty && slots.allSatisfy { $0.player?.points != nil }
            ? slots.reduce(0) { $0 + ($1.player?.points ?? 0) } : nil
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LINEUP \(entry.lineupNumber ?? 1)").font(.caption2.weight(.heavy)).tracking(0.8).foregroundStyle(DuelStyle.purple)
                    if tournamentIDs.count > 1 {
                        Text(viewModel.inviteTitle(forTournamentID: entry.tournamentID)).font(.caption.weight(.semibold))
                    }
                }
                Spacer()
                if let total {
                    Text(String(format: "%.1f FPTS", total)).font(.subheadline.weight(.bold).monospacedDigit())
                }
            }
            ForEach(slots) { slot in
                if let player = slot.player {
                    HStack(spacing: 10) {
                        PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.name).font(.subheadline.weight(.semibold))
                            Text(([player.isMVP ? "MVP · 1.5×" : player.position, player.team,
                                   player.state == .live ? "LIVE" : player.state == .final ? "FINAL" : ""])
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(player.isMVP ? DuelStyle.purple : .secondary)
                        }
                        Spacer(minLength: 4)
                        Text(player.points.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill").frame(width: 34, height: 34)
                            .background(Color.chip, in: RoundedRectangle(cornerRadius: 10))
                        Text("Hidden until game starts").font(.caption)
                        Spacer()
                    }.foregroundStyle(.secondary)
                }
            }
            if slots.contains(where: { $0.player == nil }) {
                Text("Picks appear once their games start and game data is available.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("dfs-friend-lineup-\(entry.lineupNumber ?? 1)")
    }

    private func refresh() async {
        guard let token = viewModel.accessToken else { error = "Sign in to view lineups."; return }
        do {
            let result = try await viewModel.contestFriends.lineups(in: tournamentIDs, friendID: friend.id, accessToken: token)
            guard !Task.isCancelled else { return }
            entries = result; loaded = true; error = nil
        } catch {
            if !Task.isCancelled { self.error = "Couldn't load lineups. Try again." }
        }
    }
}
