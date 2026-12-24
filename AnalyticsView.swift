import SwiftUI

struct AnalyticsView: View {
    let userID: String
    let accessToken: String
    var initialTab: Int = 0
    var accountRR: AccountRRStore? = nil

    @State private var selectedTab: Int = 0
    @State private var selectedPickemSport: String = "All"
    @State private var selectedDFSSport: String = "All"
    @State private var settledPicks: [SettledPickRecord] = []
    @State private var dfsResults: [DFSTournamentResultRecord] = []
    @State private var dfsTournaments: [String: DFSTournamentRecord] = [:]
    @State private var bestBallRows: [BestBallProfileRow] = []
    @State private var survivorRows: [SurvivorProfileRow] = []
    @State private var isLoading: Bool = true

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    // MARK: - Sport Inference

    private func pickemSport(matchId: String, matchName: String) -> String {
        // 1. ESPN-sourced picks have the sport key in the match ID
        if matchId.contains("basketball_nba") { return "NBA" }
        if matchId.contains("basketball_ncaab") { return "NCAAB" }
        if matchId.contains("baseball_mlb") { return "MLB" }
        if matchId.contains("icehockey_nhl") { return "NHL" }
        if matchId.contains("americanfootball_nfl") { return "NFL" }
        if matchId.contains("americanfootball_ncaaf") { return "NCAAF" }
        if matchId.contains("soccer_epl") { return "EPL" }
        if matchId.contains("soccer_uefa") { return "UCL" }
        if matchId.contains("tennis_") { return "Tennis" }

        // 2. Odds-only picks: infer from team names in matchName
        let name = matchName.lowercased()

        // NFL teams
        let nflTeams = ["chiefs", "eagles", "bills", "49ers", "cowboys", "ravens", "lions", "dolphins",
                        "packers", "bengals", "jets", "chargers", "seahawks", "steelers", "rams", "vikings",
                        "jaguars", "broncos", "texans", "bears", "saints", "buccaneers", "colts", "browns",
                        "falcons", "cardinals", "raiders", "titans", "commanders", "panthers", "patriots", "giants"]
        if nflTeams.contains(where: { name.contains($0) }) {
            // Distinguish NFL vs NCAAF: NFL team names are unique enough
            // But some overlap (e.g., "Tigers" could be college). Check for NFL-specific names first.
            return "NFL"
        }

        // NBA teams
        let nbaTeams = ["lakers", "celtics", "warriors", "bucks", "76ers", "sixers", "nets", "knicks",
                        "heat", "suns", "mavericks", "nuggets", "clippers", "cavaliers", "timberwolves",
                        "thunder", "grizzlies", "pelicans", "raptors", "hawks", "wizards", "pistons",
                        "rockets", "jazz", "spurs", "trail blazers", "blazers", "magic", "hornets", "pacers", "kings"]
        if nbaTeams.contains(where: { name.contains($0) }) { return "NBA" }

        // NHL teams
        let nhlTeams = ["bruins", "maple leafs", "canadiens", "red wings", "blackhawks", "penguins",
                        "flyers", "oilers", "avalanche", "lightning", "blue jackets", "wild", "predators",
                        "canucks", "flames", "senators", "islanders", "sabres", "coyotes", "kraken",
                        "hurricanes", "sharks", "ducks", "blue shirts", "golden knights", "panthers"]
        // Panthers overlap with NFL/NCAAF — check for hockey context
        if nhlTeams.contains(where: { name.contains($0) && $0 != "panthers" }) { return "NHL" }

        // MLB teams
        let mlbTeams = ["yankees", "red sox", "dodgers", "astros", "braves", "mets", "phillies",
                        "padres", "guardians", "orioles", "twins", "mariners", "blue jays", "rays",
                        "brewers", "diamondbacks", "d-backs", "white sox", "rockies", "royals", "reds",
                        "pirates", "nationals", "marlins", "athletics", "cubs", "tigers", "angels", "rangers"]
        // Tigers/Rangers overlap — but MLB "Tigers" = Detroit Tigers, NCAAF "Tigers" = Auburn/Clemson/etc.
        // Check for city + team combo patterns
        if mlbTeams.contains(where: { name.contains($0) && $0 != "tigers" && $0 != "rangers" }) { return "MLB" }

        // Soccer
        let eplTeams = ["arsenal", "chelsea", "liverpool", "manchester united", "manchester city", "man utd",
                        "man city", "tottenham", "spurs", "newcastle", "aston villa", "west ham", "brighton",
                        "crystal palace", "everton", "wolves", "wolverhampton", "fulham", "brentford",
                        "nottingham forest", "bournemouth", "luton", "burnley", "sheffield"]
        if eplTeams.contains(where: { name.contains($0) }) { return "EPL" }

        let uclTeams = ["real madrid", "barcelona", "bayern", "psg", "paris saint", "juventus", "inter milan",
                        "ac milan", "atletico madrid", "borussia dortmund", "porto", "benfica"]
        if uclTeams.contains(where: { name.contains($0) }) { return "UCL" }

        // NCAAF / NCAAB — college teams (catch-all for "@ University" or common college identifiers)
        let ncaafKeywords = ["bulldogs", "crimson tide", "volunteers", "gators", "seminoles", "wolverines",
                             "buckeyes", "longhorns", "sooners", "trojans", "ducks", "huskies", "wildcats",
                             "tigers", "rebels", "cowboys", "bears", "aggies", "knights", "cougars",
                             "mountaineers", "cyclones", "jayhawks", "hokies", "wolfpack", "tar heels",
                             "hurricanes", "cardinals", "boilermakers", "fighting irish", "spartans",
                             "cornhuskers", "razorbacks", "gamecocks", "golden gophers", "badgers",
                             "hawkeyes", "illini", "hoosiers", "nittany lions", "terrapins", "sun devils",
                             "beavers", "buffaloes", "red raiders", "horned frogs"]
        if ncaafKeywords.contains(where: { name.contains($0) }) {
            // Could be NCAAF or NCAAB — hard to tell. Default to NCAAF for football season picks.
            return "NCAAF"
        }

        return "Other"
    }

    private func dfsResultSport(_ tournamentID: String) -> String {
        if tournamentID.hasPrefix("nba-") { return "NBA" }
        if tournamentID.hasPrefix("ncaam-") { return "NCAAM" }
        if tournamentID.hasPrefix("wnba-") { return "WNBA" }
        if tournamentID.hasPrefix("mlb-") { return "MLB" }
        if tournamentID.hasPrefix("pga-") { return "PGA" }
        if tournamentID.hasPrefix("nfl-") { return "NFL" }
        if tournamentID.hasPrefix("cfb-") { return "NCAAF" }
        if tournamentID.hasPrefix("nhl-") { return "NHL" }
        if tournamentID.hasPrefix("ufc-") { return "UFC" }
        if tournamentID.hasPrefix("nascar-") { return "NASCAR" }
        if tournamentID.hasPrefix("epl-") { return "EPL" }
        if tournamentID.hasPrefix("ucl-") { return "UCL" }
        if tournamentID.hasPrefix("wc-") { return "WC" }
        return "Other"
    }

    // MARK: - Computed Pick'em Data

    private var pickemBySport: [String: [SettledPickRecord]] {
        Dictionary(grouping: settledPicks) { pickemSport(matchId: $0.matchId, matchName: $0.matchName) }
    }

    private var pickemSports: [String] {
        let sports = pickemBySport.keys.sorted()
        return sports.isEmpty ? [] : ["All"] + sports
    }

    private var filteredPicks: [SettledPickRecord] {
        if selectedPickemSport == "All" { return settledPicks }
        return pickemBySport[selectedPickemSport] ?? []
    }

    // MARK: - Computed DFS Data

    /// Tiers, Brackets (and any Survivor row) share dfs_tournament_results
    /// but belong to the Fantasy tab.
    private func isFantasyResult(_ r: DFSTournamentResultRecord) -> Bool {
        DFSViewModel.isFantasyModeTid(r.tournamentID.components(separatedBy: "#group-").first ?? r.tournamentID)
    }

    private var dfsOnlyResults: [DFSTournamentResultRecord] {
        let ids = accountRR?.completeResultIDs(for: userID)
        return dfsResults.filter { result in
            guard !isFantasyResult(result), !result.isBot, !result.tournamentID.contains("#group-") else { return false }
            if let ids { return ids.contains(result.id.lowercased()) }
            let tournament = dfsTournaments[result.tournamentID]
            return tournament?.isSettled != false && (tournament?.lockTime ?? .distantPast) <= Date()
        }
    }

    private var dfsBySport: [String: [DFSTournamentResultRecord]] {
        Dictionary(grouping: dfsOnlyResults) { dfsResultSport($0.tournamentID) }
    }

    private var dfsSports: [String] {
        let sports = dfsBySport.keys.sorted()
        return sports.isEmpty ? [] : ["All"] + sports
    }

    private var filteredDFS: [DFSTournamentResultRecord] {
        if selectedDFSSport == "All" { return dfsOnlyResults }
        return dfsBySport[selectedDFSSport] ?? []
    }

    // MARK: - Computed Fantasy Data

    /// Tiers / Bracket results, newest first. Survivor pools come from
    /// their own tables (survivorRows), so a stray survivor- row is skipped.
    private var tiersResults: [DFSTournamentResultRecord] {
        dfsResults
            .filter { isFantasyResult($0) && !$0.tournamentID.hasPrefix("survivor-") }
            .sorted { (dfsTournaments[$0.tournamentID]?.lockTime ?? $0.createdAt ?? .distantPast)
                    > (dfsTournaments[$1.tournamentID]?.lockTime ?? $1.createdAt ?? .distantPast) }
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            DuelSegmentedControl(options: [0, 1, 2], selection: $selectedTab) { ["Pick'em", "DFS", "Fantasy"][$0] }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if isLoading {
                Spacer()
                ProgressView()
                Spacer()
            } else if selectedTab == 0 {
                pickemContent
            } else if selectedTab == 1 {
                dfsContent
            } else {
                fantasyContent
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Analytics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            selectedTab = initialTab
            await loadAllData()
        }
    }

    // MARK: - Pick'em Content

    private var pickemContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if pickemSports.isEmpty {
                    emptyState(icon: "sportscourt", message: "No pick'em data yet")
                } else {
                    sportPillSelector(sports: pickemSports, selected: $selectedPickemSport)
                    pickemSummaryCard
                    pickemResultsList
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private var pickemSummaryCard: some View {
        let picks = filteredPicks
        let wins = picks.filter { $0.result == "win" }.count
        let losses = picks.filter { $0.result == "loss" }.count
        let total = wins + losses
        let winRate = total > 0 ? Int((Double(wins) / Double(total)) * 100) : 0
        let rrDelta = picks.reduce(0) { $0 + $1.rrDelta }

        return VStack(spacing: 16) {
            HStack(spacing: 0) {
                summaryStatView(title: "Record", value: "\(wins)-\(losses)")
                dividerLine
                summaryStatView(title: "Win Rate", value: "\(winRate)%")
                dividerLine
                summaryStatView(title: "RR", value: "\(rrDelta >= 0 ? "+" : "")\(rrDelta)", valueColor: rrDelta >= 0 ? .green : .red)
            }
        }
        .padding(.vertical, 4)
        .profileSurface()
    }

    private var pickemResultsList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ProfileSectionTitle(title: "Recent picks", icon: "checkmark.seal.fill", count: filteredPicks.count)
                .padding(.bottom, 8)
            ForEach(filteredPicks) { pick in
                ProfilePickHistoryRow(title: pick.matchName, pick: pick.pickedTeam,
                    date: (pick.createdAt ?? pick.settledAt)?.formatted(.dateTime.month(.abbreviated).day().year()) ?? "",
                    status: pick.result == "win" ? .won : pick.result == "loss" ? .lost : .settled, rrChange: pick.rrDelta,
                    category: selectedPickemSport == "All" ? pickemSport(matchId: pick.matchId, matchName: pick.matchName) : nil,
                    finalScoreMatchID: pick.matchId, dateStyle: .dateTime.month(.abbreviated).day().year())
                if pick.id != filteredPicks.last?.id { Divider() }
            }
        }.profileSurface()
    }

    // MARK: - DFS Content

    private var dfsContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if dfsSports.isEmpty {
                    emptyState(icon: "person.3", message: "No DFS data yet")
                } else {
                    sportPillSelector(sports: dfsSports, selected: $selectedDFSSport)
                    dfsSummaryCard
                    dfsResultsList
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    /// Return the stored rrDelta which accounts for tie-pooling.
    private func recalculatedDFSRR(_ result: DFSTournamentResultRecord) -> Int {
        result.rrDelta
    }

    private var dfsSummaryCard: some View {
        let results = filteredDFS
        let summary = selectedDFSSport == "All" ? accountRR?.snapshot(for: userID) : nil
        let contests = summary?.dfs_count ?? results.count
        let rrDelta = summary?.dfs ?? results.reduce(0) { $0 + recalculatedDFSRR($1) }
        let avgFinish: String = {
            guard !results.isEmpty else { return "-" }
            let avgRank = Double(results.reduce(0) { $0 + $1.rank }) / Double(results.count)
            return String(format: "%.0f", avgRank)
        }()

        return VStack(spacing: 16) {
            HStack(spacing: 0) {
                summaryStatView(title: "Contests", value: "\(contests)")
                dividerLine
                summaryStatView(title: "Avg Finish", value: "#\(avgFinish)")
                dividerLine
                summaryStatView(title: "RR", value: "\(rrDelta >= 0 ? "+" : "")\(rrDelta)", valueColor: rrDelta >= 0 ? .green : .red)
            }
        }
        .padding(.vertical, 4)
        .profileSurface()
    }

    private var dfsResultsList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ProfileSectionTitle(title: "Contest history", icon: "person.3.fill", count: filteredDFS.count)
                .padding(.bottom, 8)
            ForEach(filteredDFS) { result in
                let sport = dfsResultSport(result.tournamentID)
                let tournament = dfsTournaments[result.tournamentID]
                let totalEntries = tournament?.totalEntries ?? DFSViewModel.entryCountFromTournamentID(result.tournamentID)
                NavigationLink {
                    DFSEntryResultView(tournamentID: result.tournamentID, entryID: result.id, accessToken: accessToken, entryName: result.entryName, initialRecord: result, initialTournament: tournament)
                } label: {
                    ProfileContestHistoryRow(title: tournament?.title ?? "\(sport) contest", category: sport,
                        rank: result.rank, total: totalEntries, points: result.totalPoints,
                        date: tournament?.lockTime ?? result.createdAt,
                        rrChange: recalculatedDFSRR(result), showsChevron: true)
                }.buttonStyle(.plain)
                if result.id != filteredDFS.last?.id { Divider() }
            }
        }.profileSurface()
    }

    // MARK: - Fantasy Content

    private var fantasyContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if bestBallRows.isEmpty && survivorRows.isEmpty && tiersResults.isEmpty {
                    emptyState(icon: "star.circle", message: "No fantasy data yet")
                } else {
                    fantasySummaryCard
                    fantasyResultsList
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    /// Settled RR only (a running league's buy-in isn't realized yet), so
    /// it matches the Fantasy split on the profile.
    private var fantasySummaryCard: some View {
        let tiers = tiersResults
        let leagues = bestBallRows.count + survivorRows.count + tiers.count
        let wins = bestBallRows.filter { $0.isCompleted && $0.rank == 1 }.count
            + survivorRows.filter { $0.isFinal && $0.isWinner }.count
            + tiers.filter { $0.rank == 1 }.count
        let rr = bestBallRows.compactMap(\.rrNet).reduce(0, +)
            + survivorRows.compactMap(\.rrNet).reduce(0, +)
            + tiers.reduce(0) { $0 + $1.rrDelta }

        return HStack(spacing: 0) {
            summaryStatView(title: "Leagues", value: "\(leagues)")
            dividerLine
            summaryStatView(title: "Wins", value: "\(wins)")
            dividerLine
            summaryStatView(title: "RR", value: "\(rr >= 0 ? "+" : "")\(rr)", valueColor: rr >= 0 ? .green : .red)
        }
        .padding(.vertical, 4)
        .profileSurface()
    }

    private var fantasyResultsList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ProfileSectionTitle(title: "Leagues & contests", icon: "star.circle.fill").padding(.bottom, 8)
            ProfileFantasyLeagueRows(bestBall: bestBallRows, survivor: survivorRows)
            ForEach(tiersResults) { result in
                let tournament = dfsTournaments[result.tournamentID]
                ProfileContestHistoryRow(title: tournament?.title ?? fantasyModeLabel(result.tournamentID),
                    category: fantasyModeLabel(result.tournamentID), rank: result.rank,
                    total: tournament?.totalEntries ?? 0, points: result.totalPoints,
                    date: tournament?.lockTime ?? result.createdAt, rrChange: result.rrDelta)
                if result.id != tiersResults.last?.id { Divider() }
            }
        }.profileSurface()
    }

    private func fantasyModeLabel(_ tid: String) -> String {
        if tid.hasPrefix(CFBPlayoffTiers.tournamentPrefix) { return "CFB TIERS" }
        if tid.hasPrefix("nba-playoffs-") { return "NBA TIERS" }
        if tid.hasPrefix("mlb-postseason-") { return "MLB TIERS" }
        if tid.hasPrefix("world-cup-") { return "SOCCER TIERS" }
        if tid.contains("-atp-") || tid.contains("-wta-") { return "TENNIS BRACKET" }
        return "GOLF TIERS"
    }

    private func sportPillSelector(sports: [String], selected: Binding<String>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sports, id: \.self) { sport in
                    Button {
                        selected.wrappedValue = sport
                    } label: {
                        Text(sport)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(selected.wrappedValue == sport ? brandPurple : Color.chip)
                            .foregroundStyle(selected.wrappedValue == sport ? .white : .primary)
                            .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func summaryStatView(title: String, value: String, valueColor: Color = .primary) -> some View {
        VStack(spacing: 6) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(valueColor)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(Color(.systemGray5))
            .frame(width: 1, height: 36)
    }

    private func emptyState(icon: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func sportColor(_ sport: String) -> Color {
        switch sport {
        case "NBA": return .orange
        case "NCAAB", "NCAAM": return .blue
        case "WNBA": return .orange
        case "MLB": return .red
        case "NHL": return .cyan
        case "NFL": return .brown
        case "NCAAF": return .indigo
        case "PGA": return .green
        case "EPL", "UCL": return .purple
        case "Tennis": return .mint
        default: return brandPurple
        }
    }

    // MARK: - Data Loading

    private func loadAllData() async {
        isLoading = true

        let pageSize = 200

        async let picksTask: [SettledPickRecord] = {
            var all: [SettledPickRecord] = []
            var offset = 0
            while true {
                guard let fetched = try? await SupabaseService.shared.fetchSettledPicks(
                    userID: userID, limit: pageSize, offset: offset, accessToken: accessToken
                ) else { break }
                all.append(contentsOf: fetched)
                if fetched.count < pageSize { break }
                offset += fetched.count
            }
            return all
        }()

        async let dfsTask: [DFSTournamentResultRecord] = {
            var all: [DFSTournamentResultRecord] = []
            var offset = 0
            while true {
                guard let fetched = try? await SupabaseService.shared.fetchUserDFSHistory(
                    userID: userID, limit: pageSize, offset: offset, accessToken: accessToken
                ) else { break }
                all.append(contentsOf: fetched)
                if fetched.count < pageSize { break }
                offset += fetched.count
            }
            return all
        }()

        async let bestBallTask = ProfileFantasyLeagues.loadBestBall(userID: userID, accessToken: accessToken)
        async let survivorTask = ProfileFantasyLeagues.loadSurvivor(userID: userID, accessToken: accessToken)

        let (picks, dfs) = await (picksTask, dfsTask)
        // Every contest in this history, not just the 200 most recent
        // (older ones lost their titles and showed a 500-entry field).
        let tournaments = try? await SupabaseService.shared.fetchTournaments(
            ids: Array(Set(dfs.map(\.tournamentID))), accessToken: accessToken
        )
        settledPicks = picks
        // Drop admin-deleted contests. The delete action adds the tid to
        // `DFSViewModel.excludedTournamentIDs` (which My Contests / dfsHistory
        // already honor at read time). Analytics fetches results straight from
        // the server, so without this filter the deleted contests — and their
        // unwanted RR — kept showing here.
        let excluded = DFSViewModel.excludedTournamentIDs
        if let tournaments {
            dfsTournaments = Dictionary(tournaments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        dfsResults = (excluded.isEmpty ? dfs : dfs.filter { !excluded.contains($0.tournamentID) })
            .sortedByContestDate(dfsTournaments)

        let (bestBall, survivor) = await (bestBallTask, survivorTask)
        bestBallRows = bestBall ?? []
        survivorRows = survivor ?? []

        isLoading = false
    }
}
