import SwiftUI
@testable import DuelFantasy

/// Repeatable in-memory matchups. No user sessions, external portraits or writes.
enum StorePage: String, CaseIterable {
    case picks = "01-Pickem"
    case lineup = "02-Lineup"
    case live = "03-Live-Scoring"
    case lobby = "04-DFS-Arena"
    case form = "05-Player-Stats"
    case fantasy = "06-Best-Ball"
    case rankings = "07-Rankings"

    var title: (String, String) {
        switch self {
        case .picks: ("MAKE YOUR", "PICKS")
        case .lineup: ("BUILD YOUR", "LINEUP")
        case .live: ("TRACK EVERY", "POINT")
        case .lobby: ("CHOOSE YOUR", "CONTEST")
        case .form: ("CHECK THE", "STATS")
        case .fantasy: ("PLAY ALL", "SEASON")
        case .rankings: ("CLIMB THE", "RANKS")
        }
    }
    var dark: Bool { ![.lobby, .form].contains(self) }
}

@MainActor
struct StoreScreens: View {
    let page: StorePage
    let model: DFSViewModel
    let now: Date

    init(page: StorePage) {
        self.page = page
        let now = Date()
        self.now = now
        let sport = page == .lineup ? "CFB" : page == .lobby ? "NFL" : "NBA"
        let vm = DFSViewModel(sport: sport)
        self.model = vm
        if page == .lineup || page == .live { Self.loadLineup(vm, live: page == .live, now: now) }
        if page == .lobby { Self.loadLobby(vm, now: now) }
    }

    var body: some View {
        VStack(spacing: 12) {
            switch page {
            case .picks: pickem
            case .lineup:
                ZStack {
                    Text("Build Lineup").font(.headline)
                    HStack {
                        Image(systemName: "chevron.left")
                        Spacer()
                        Image(systemName: "magnifyingglass")
                        Image(systemName: "arrow.up.arrow.down")
                    }.font(.title3).foregroundStyle(DuelStyle.purple)
                }.frame(height: 36)
                DFSLineupBuilderView(viewModel: model).padding(.horizontal, -16)
            case .live: DFSLiveContestView(viewModel: model)
            case .lobby: lobby
            case .form:
                ZStack {
                    Text("Jordan Ellis").font(.headline)
                    Text("Done").font(.headline).foregroundStyle(DuelStyle.purple)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.frame(height: 36)
                DFSPlayerDetailView(storePlayer: StoreRoster.players(basketball: true)[0], logs: logs)
            case .fantasy: fantasy
            case .rankings: rankings
            }
        }
        .padding(.top, 18).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .top)
        .tint(DuelStyle.purple)
    }

    private var pickem: some View {
        let live = Match(id: "east", league: "NBA", awayTeam: "New York Knicks", homeTeam: "Boston Celtics",
                         startsAt: now.addingTimeInterval(-5400), state: "in", statusDetail: "Q4  5:42",
                         awayScore: 104, homeScore: 101, options: [
                            PickOption(team: "New York Knicks", gainRR: 14, lossRR: 10),
                            PickOption(team: "Boston Celtics", gainRR: 10, lossRR: 14)
                         ], awayRecord: "16–7", homeRecord: "18–5",
                         awayIdentity: .init(abbreviation: "NY", logo: nil, color: "4088FF"),
                         homeIdentity: .init(abbreviation: "BOS", logo: nil, color: "00CC7A"))
        let later = Calendar.current.date(bySettingHour: 20, minute: 20, second: 0, of: now)!
        let next = Match(id: "west", league: "NFL", awayTeam: "Buffalo Bills", homeTeam: "Kansas City Chiefs",
                         startsAt: later > now ? later : later.addingTimeInterval(86400), state: "pre", statusDetail: "",
                         awayScore: nil, homeScore: nil, options: [
                            PickOption(team: "Buffalo Bills", gainRR: 11, lossRR: 10),
                            PickOption(team: "Kansas City Chiefs", gainRR: 10, lossRR: 11)
                         ], awayRecord: "8–3", homeRecord: "9–2",
                         awayIdentity: .init(abbreviation: "BUF", logo: nil, color: "3974FF"),
                         homeIdentity: .init(abbreviation: "KC", logo: nil, color: "F23C4E"))
        return Group {
            DuelMasthead(title: "DuelFantasy")
            DuelPickemHero(name: "FastBreak", rr: 3240, record: "84–56", winRate: "60%", streak: "W5", breakdown: [])
            VStack(spacing: 3) {
                HStack {
                    Text("GAME BOARD").font(.duelDisplay(24))
                    Text("18").font(.caption.bold()).foregroundStyle(DuelStyle.purple)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(DuelStyle.purple.opacity(0.1), in: Capsule())
                    Spacer()
                    Label("All markets", systemImage: "slider.horizontal.3").font(.caption.bold()).foregroundStyle(DuelStyle.purple)
                }.frame(minHeight: 40)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        DuelSportPill(label: "All", selected: true) {}
                        DuelSportPill(label: "My picks", selected: false, count: 3) {}
                        DuelSportPill(label: "Live", selected: false, count: 1) {}
                        ForEach(["NBA", "NFL", "NHL", "NCAAM", "EPL", "NCAAF"], id: \.self) { league in
                            DuelSportPill(label: league, selected: false) {}
                        }
                    }.padding(.horizontal, 16)
                }.padding(.horizontal, -16)
            }
            VStack(spacing: 7) {
                PickemScoreboard(match: live, pickedTeam: live.awayTeam).padding(.bottom, 5)
                Divider().padding(.bottom, 4)
                PickemReceipt(market: "Winner", pick: live.awayTeam, price: live.options.first, settled: false)
            }.storeCard(border: DuelStyle.live.opacity(0.45))
            VStack(spacing: 7) {
                PickemScoreboard(match: next, pickedTeam: next.homeTeam).padding(.bottom, 5)
                Divider().padding(.bottom, 4)
                PickemMarketRow(game: next, market: next, label: "WINNER", selection: next.homeTeam, resolved: false) { _ in }
                line(next, "MARGIN", "Buffalo Bills +1.5", "Kansas City Chiefs -1.5")
                line(next, "TOTAL", "Over 48.5", "Under 48.5")
            }.storeCard()
        }
    }

    private func line(_ game: Match, _ label: String, _ left: String, _ right: String) -> some View {
        let market = Match(id: game.id + "|" + label, league: game.league, awayTeam: game.awayTeam, homeTeam: game.homeTeam,
                           startsAt: game.startsAt, state: "pre", statusDetail: "", awayScore: nil, homeScore: nil,
                           options: [left, right].map { PickOption(team: $0, gainRR: 10, lossRR: 10) })
        return PickemMarketRow(game: game, market: market, label: label, selection: nil, resolved: false) { _ in }
    }

    private static func loadLobby(_ vm: DFSViewModel, now: Date) {
        let start = DFSSlateDateScope.calendar.startOfDay(for: now).addingTimeInterval(13 * 3600)
        let day = DFSSlateDateScope.key(start)
        let teams = [("BUF", "KC"), ("PHI", "DAL"), ("CHI", "DET"), ("MIN", "GB"), ("PIT", "BAL"),
                     ("CAR", "TB"), ("LAR", "SF"), ("NYG", "WAS"), ("DEN", "LAC"), ("SEA", "ARI")]
        vm.slateGames = teams.enumerated().map { index, teams in
            DFSSlateGame(id: "\(index)", awayTeam: teams.0, homeTeam: teams.1,
                         startTime: start.addingTimeInterval(index < 5 ? 0 : 3.25 * 3600))
        }
        for index in [-1, 0, 1] {
            vm.tournaments += [2, 3, 5, 10, 2000].map { size in
                let single = index >= 0
                let name = single ? "\(teams[index].0) @ \(teams[index].1)" : "Main Slate"
                let suffix = single ? "sg-\(index)-\(size)" : "\(size)"
                return DFSTournament(id: "nfl-\(day)-\(suffix)", title: name, league: "NFL", entryCount: size,
                                     lineupSize: single ? 6 : 9, salaryCap: 50000,
                                     isSingleGame: single, tournamentType: single ? .singleGame : .main,
                                     gameID: single ? "\(index)" : nil)
            }
        }
    }

    private var lobby: some View {
        Group {
            DuelMasthead(title: "DFS Arena")
            HStack(spacing: 0) {
                DuelTabLabel(title: "Today", icon: "square.grid.2x2.fill", selected: true)
                DuelTabLabel(title: "My Contests", icon: "ticket.fill", selected: false)
            }
            DFSSportRail(sports: [.nfl, .nba, .nhl, .cfb, .ncaam, .epl], eligibleCount: 12,
                         selected: .constant(.nfl), expanded: .constant(false)).padding(.horizontal, -16)
            DFSLobbyHeading(first: .classic, formats: DFSLobbyFormat.allCases, selection: .constant(.all))
            DFSTournamentCard(viewModel: model, title: "Main Slate", startLabel: "Locks 1:00 PM", icon: "sportscourt.fill",
                              tournaments: model.tournaments.filter { !$0.isSingleGame }, selectedSize: .constant(2000))
            DuelSectionHeading(title: "Single game", subtitle: "MVP earns 1.5× points and costs 1.5× salary")
            ForEach(0..<2, id: \.self) { i in
                DFSTournamentCard(viewModel: model, title: i == 0 ? "BUF @ KC" : "PHI @ DAL", startLabel: "1:00 PM",
                                  icon: "bolt.fill", tournaments: model.tournaments.filter { $0.gameID == "\(i)" },
                                  selectedSize: .constant(i == 0 ? 2 : 5))
            }
        }
    }

    private static func loadLineup(_ vm: DFSViewModel, live: Bool, now: Date) {
        let start = now.addingTimeInterval(live ? -5400 : 86400)
        let key = DFSSlateDateScope.key(DFSSlateDateScope.slateDay(start))
        let t = DFSTournament(id: "\(vm.sport.lowercased())-\(key)-sg-game-2000",
                              title: live ? "NY @ BOS" : "TEX @ UGA", league: vm.sport, entryCount: 2000,
                              lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "game")
        let players = StoreRoster.players(basketball: live)
        vm.tournaments = [t]
        vm.activeTournamentID = t.id
        vm.slateGames = [DFSSlateGame(id: "game", awayTeam: live ? "NY" : "TEX", homeTeam: live ? "BOS" : "UGA",
                                      startTime: start, state: live ? "in" : "pre")]
        vm.players = players
        vm.singleGamePlayers = ["game": players]
        vm.averagePlayerPoints = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0.projectedPoints) })
        vm.selectedPlayerIDs = Set((live ? [0, 1, 2, 3, 4, 5] : [0, 1, 3]).map { players[$0].id })
        vm.mvpPlayerID = players[0].id
        guard live else { return }
        vm.liveGameInfo["game"] = DFSGameLiveInfo(id: "game", awayTeam: "NY", homeTeam: "BOS", awayScore: 104,
                                                   homeScore: 101, clock: "5:42", period: 4, state: "in")
        let stats = [(28, 4, 9, 2, 0, 3), (24, 6, 4, 1, 1, 4), (18, 9, 3, 2, 1, 2),
                     (15, 8, 4, 1, 2, 1), (12, 11, 1, 0, 2, 0), (13, 3, 6, 1, 0, 3)]
        var total = 0.0
        for (index, row) in stats.enumerated() {
            let (p, r, a, s, b, threes) = row
            let player = players[index]
            let value = DKBasketballScoring.points(pts: p, threes: threes, reb: r, ast: a, stl: s, blk: b, tov: 2)
            vm.livePlayerPoints[player.id] = value
            total += value * (index == 0 ? 1.5 : 1)
            let made = (p - threes) / 2 - 1
            let ft = p - made * 2 - threes
            vm.livePlayerStats[player.id] = DFSPlayerLiveStats(name: player.name, points: p, rebounds: r, assists: a,
                steals: s, blocks: b, turnovers: 2, minutes: "32", fgm: made, fga: made + 7, threePM: threes,
                threePA: threes + 3, ftm: ft, fta: ft, fantasyPoints: value, gameStatus: "Q4 5:42",
                gameFinal: false, gameID: "game", team: player.team)
        }
        vm.latestResult = DFSResult(id: UUID(), tournamentTitle: t.title, rank: 7, totalEntries: t.entryCount,
                                    lineupPoints: total, rrDelta: 180, loggedAt: now, tournamentId: t.id)
        for i in 1...t.entryCount {
            let row = DFSLeaderboardEntry(id: UUID(), name: i == 7 ? "FastBreak" : "Squad\(i)", rank: i,
                                          points: total + Double(7 - i) * 0.0625, isCurrentUser: i == 7)
            vm.leaderboardEntries.append(row)
            let starts = [0, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 6, 7, 8, 9, 9, 9]
            let startIndex = i == 7 ? 0 : starts[i % starts.count]
            let ids = (0..<6).map { players[(startIndex + $0) % players.count].id }
            vm.fieldEntries.append(DFSFieldEntry(id: row.id, name: row.name, playerIDs: ids, isCurrentUser: i == 7))
        }
    }

    private var logs: [DFSPlayerGameLog] {
        let games = [("BKN", 34, 5, 11, 2), ("ATL", 23, 3, 8, 1), ("CHI", 27, 6, 9, 3),
                     ("MIA", 19, 4, 6, 1), ("TOR", 31, 5, 7, 2), ("ORL", 26, 3, 9, 0),
                     ("PHI", 22, 7, 7, 3), ("CLE", 24, 6, 10, 1), ("IND", 32, 4, 8, 2), ("MIL", 28, 5, 5, 1)]
        return games.enumerated().map { i, game in
            let (team, p, r, a, s) = game
            let value = DKBasketballScoring.points(pts: p, threes: 3, reb: r, ast: a, stl: s, blk: 0, tov: 2)
            let date = now.addingTimeInterval(-Double(i * 2 + 2) * 86400)
            let shots = (p - 6) / 2, ft = p - (shots * 2 + 3)
            return DFSPlayerGameLog(id: "\(i)", date: date.formatted(.dateTime.month(.defaultDigits).day()), sortDate: date,
                                    opponent: (i % 3 == 0 ? "@ " : "vs ") + team, minutes: "\(36 - i % 5)", points: p,
                                    rebounds: r, assists: a, steals: s, blocks: 0, turnovers: 2,
                                    fgm: shots, fga: shots + 9, threePM: 3, threePA: 6, ftm: ft, fta: ft + 1, fantasyPoints: value)
        }
    }

    private var fantasy: some View {
        Group {
            DuelMasthead(title: "Fantasy")
            DuelSectionHeading(title: "Find a contest", subtitle: "Season leagues, drafts and tournaments")
            FantasyLeagueFeatureCard()
            DuelSectionHeading(title: "Season tournaments")
            FantasyTournamentCard(config: .nba, status: .live, entryCount: 2)
            FantasyTournamentCard(config: .nfl, status: .live, entryCount: 3)
        }
    }

    private var rankings: some View {
        let friends = ["CornerThree", "SnapCount", "FastBreak", "ClutchTime", "FullCourt", "BlitzCity", "PlayAction", "IcyHands"]
        return Group {
            DuelMasthead(title: "Profile")
            ProfilePageTabs(selection: .constant(.rankings))
            HStack {
                DuelSectionHeading(title: "Leaderboards", subtitle: "See where you and your friends stand.")
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text("All Time")
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.caption.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                    .padding(.horizontal, 12).frame(minHeight: 44).background(Color.card, in: Capsule())
            }
            DuelSegmentedControl(options: ContentView.LeaderboardGameFilter.allCases, selection: .constant(.all)) { $0.rawValue }
            ProfileRankingSummary(rank: 3, score: 3240, mode: "All modes", period: "All Time")
            VStack(alignment: .leading, spacing: 12) {
                ProfileSectionTitle(title: "Top 100", icon: "trophy.fill", subtitle: "The DuelFantasy community")
                VStack(spacing: 2) {
                    ForEach(friends.indices, id: \.self) { i in
                        let user = LeaderboardProfile(id: "\(i)", username: friends[i], rrScore: [3570,3385,3240,3192,2980,2860,2650,2542][i],
                                                      wins: 96 - i * 6, losses: 50 + 3 * i, avatarUrl: nil)
                        ProfileStandingRow(rank: i + 1, profile: user, isMe: i == 2)
                    }
                }
            }.storeCard()
        }
    }
}

private extension View {
    func storeCard(border: Color = DuelStyle.border) -> some View {
        padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(border))
    }
}
