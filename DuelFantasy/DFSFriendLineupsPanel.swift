import SwiftUI

struct DFSFriendLineupSlot: Identifiable {
    let id: Int
    /// Unstarted picks are redacted before presentation, including accessibility.
    let player: DFSFriendLineupPlayer?
}

/// All details are built only after the individual pick is safe to reveal.
struct DFSFriendLineupPlayer: Identifiable {
    let id: String
    let name: String
    let team: String
    let position: String
    let points: Double?
    let isMVP: Bool
    let state: DFSContestPlayerPreview.State
    /// Actual submitted cost, including the captain multiplier exactly once.
    let salary: Int?
    let ownership: DFSPlayerOwnership?
    let game: DFSGameSummary?
    let stats: DFSPlayerLiveStats?

    func statChips(sport: String, page: Int) -> [DFSStatChip] {
        guard let stats else { return [] }
        switch sport.uppercased() {
        case "NFL", "CFB": return DFSStatChipBuilder.football(stats)
        case "EPL", "UCL", "WC": return DFSStatChipBuilder.soccer(stats)
        case "NHL": return DFSStatChipBuilder.hockey(stats, isGoalie: position == "G")
        case "MLB": return DFSStatChipBuilder.baseball(stats, isPitcher: ["P", "SP", "RP"].contains(position))
        case "PGA": return DFSStatChipBuilder.golf(stats)
        case "NASCAR": return DFSStatChipBuilder.racing(stats)
        case "UFC": return DFSStatChipBuilder.mma(stats)
        default: return DFSHoopsBox.columns(page: page).map {
            DFSStatChip(value: DFSHoopsBox.value($0.label, stats), label: $0.label)
        }
        }
    }
}

struct DFSFriendLineupSummary {
    let slots: [DFSFriendLineupSlot]
    // Even a combined salary can disclose information about hidden picks.
    var salary: Int? {
        guard !slots.isEmpty, slots.allSatisfy({ $0.player?.salary != nil }) else { return nil }
        return slots.reduce(0) { $0 + ($1.player?.salary ?? 0) }
    }
    var points: Double? {
        guard !slots.isEmpty, slots.allSatisfy({ $0.player?.points != nil }) else { return nil }
        return slots.reduce(0) { $0 + ($1.player?.points ?? 0) }
    }
}

extension DFSViewModel {
    func friendLineupSlots(_ entry: DFSEntryRecord, now: Date = Date()) -> [DFSFriendLineupSlot] {
        guard let tournament = tournaments.first(where: { $0.id == entry.tournamentID }) else {
            return entry.lineupPlayerIDs.indices.map { .init(id: $0, player: nil) }
        }
        let singleGameID = singleGameID(for: tournament)
        let showdownPool = singleGameID.flatMap { singleGamePlayers[$0] } ?? []
        let pool = Dictionary((showdownPool + players).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentScores = livePointsBelongToSlate(ofParentTournamentID: entry.tournamentID)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let day = Self.embeddedSlateDay(from: entry.tournamentID)
        let ownership = friendLineupOwnership(in: tournament, pool: pool, entry: entry)
        return entry.lineupPlayerIDs.enumerated().map { index, id in
            let player = pool[id]
            let candidate = currentScores ? livePlayerStats[id] : nil
            let gameID = singleGameID ?? player?.gameID ?? candidate?.gameID
            let game = slateGames.first { $0.id == gameID }
            let gameMatchesSlate = game.map { game in day.map {
                calendar.isDate(game.startTime.addingTimeInterval(-4 * 3600), inSameDayAs: $0)
            } ?? false } ?? false
            let info = gameMatchesSlate ? gameID.flatMap { liveGameInfo[$0] } : nil
            let state = gameMatchesSlate ? (info?.state ?? game?.state) : nil
            let gameStarted = gameMatchesSlate && (state == "in" || state == "post" || game.map { now >= $0.startTime } == true)
            // Golf/fight cards lock together; team sports retain per-game privacy.
            let eventLocked = ["UFC", "PGA", "NASCAR"].contains(tournament.league.uppercased()) && now >= lockTimeForTournament(tournament)
            guard gameStarted || eventLocked else { return .init(id: index, player: nil) }
            let statsMatchGame = candidate?.gameID == nil || candidate?.gameID == gameID
            let stats = statsMatchGame ? candidate : nil
            let mvp = tournament.isSingleGame && index == 0
            let savedName = entry.lineupPlayerNames.flatMap { index < $0.count ? $0[index] : nil }
            let points = currentScores && statsMatchGame ? livePlayerPoints[id].map { $0 * (mvp ? 1.5 : 1) } : nil
            let baseSalary = [entry.lineupPlayerSalaries?[id], tournamentPlayerSalaries[entry.tournamentID]?[id],
                tournament.isSingleGame ? showdownPool.first { $0.id == id }?.salary : player?.salary]
                .compactMap { $0 }.first { $0 > 0 }
            let team = player?.team ?? stats?.team ?? ""
            let summary = showsTeamGameScores && gameMatchesSlate ? DFSGameSummary(info: info, game: game,
                team: team, fallbackStatus: stats?.gameStatus, fallbackFinal: stats?.gameFinal == true) : nil
            return .init(id: index, player: .init(id: id,
                name: player?.name ?? savedName ?? stats?.name ?? decodedStubName(for: id) ?? "Player",
                team: team, position: player?.position ?? "", points: points, isMVP: mvp,
                state: state == "post" || stats?.gameFinal == true ? .final : state == "in" ? .live : .unknown,
                salary: baseSalary.map { Int(Double($0) * (mvp ? 1.5 : 1)) }, ownership: ownership[id],
                game: summary, stats: stats))
        }
    }

    private func friendLineupOwnership(in tournament: DFSTournament, pool: [String: DFSPlayer], entry: DFSEntryRecord) -> [String: DFSPlayerOwnership] {
        let field = friendLineupField(for: tournament.id)
        // A single cached human entry is not a 100%-owned field.
        guard !field.isEmpty, field.count == tournament.entryCount else { return [:] }
        var names = pool.mapValues(\.name)
        for (index, id) in entry.lineupPlayerIDs.enumerated() {
            if names[id] == nil, let saved = entry.lineupPlayerNames, index < saved.count { names[id] = saved[index] }
        }
        var keys: [String: String] = [:]
        func key(_ id: String) -> String {
            if let cached = keys[id] { return cached }
            let resolved = names[id] ?? cachedPlayerName(for: id) ?? id
            let result = dfsOwnershipNameKey(resolved)
            keys[id] = result
            return result
        }
        var counter = DFSOwnershipCounter(hasMVP: tournament.isSingleGame)
        for row in field { counter.record(lineup: row.playerIDs.map { key($0) }) }
        return Dictionary(entry.lineupPlayerIDs.compactMap { id in
            counter.ownership(for: key(id)).map { (id, $0) }
        }, uniquingKeysWith: { first, _ in first })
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
    @State private var hoopsStatPage = 0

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
        let summary = DFSFriendLineupSummary(slots: slots)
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
            }
            if slots.contains(where: { $0.player != nil }) {
                boxScoreHeader
            }
            ForEach(slots) { slot in
                if let player = slot.player {
                    DFSFriendLineupPlayerRow(player: player, sport: viewModel.sport, hoopsStatPage: hoopsStatPage)
                } else {
                    HStack(spacing: 9) {
                        Image(systemName: "lock.fill").frame(width: 36, height: 36)
                            .background(Color.chip, in: RoundedRectangle(cornerRadius: 10))
                        Text("Hidden until game starts").font(.caption)
                        Spacer()
                    }.foregroundStyle(.secondary).padding(.vertical, 4)
                }
                if slot.id != slots.last?.id { Divider().padding(.leading, 45) }
            }
            if summary.salary != nil || summary.points != nil {
                HStack {
                    if let salary = summary.salary {
                        Text("$\(viewModel.formatSalary(salary)) salary").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let points = summary.points {
                        Text(String(format: "%.1f FPTS", points))
                            .font(.subheadline.weight(.heavy).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                    }
                }.padding(.top, 4)
            }
            if slots.contains(where: { $0.player == nil }) {
                Text("Picks appear once their games start and game data is available.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("dfs-friend-lineup-\(entry.lineupNumber ?? 1)")
    }

    private var boxScoreHeader: some View {
        HStack {
            Text("BOX SCORE").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            Spacer()
            if ["NBA", "WNBA", "NCAAM"].contains(viewModel.sport) {
                Menu {
                    Button("PTS · REB · AST · STL · BLK") { hoopsStatPage = 0 }
                    Button("3PM · TO · Bonuses") { hoopsStatPage = 1 }
                } label: {
                    HStack(spacing: 5) {
                        Text(hoopsStatPage == 0 ? "Box score" : "3PM · TO · Bonuses")
                        Image(systemName: "chevron.down")
                    }.font(.caption.weight(.semibold)).foregroundStyle(DuelStyle.purple).frame(minHeight: 44)
                }.accessibilityLabel("Choose box score statistics")
            }
        }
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
