import Foundation

/// A final header can arrive before the full player box score. Require both
/// teams' offensive participation counts to reconcile before inferring DNPs,
/// caching final stats, or settling a football contest.
nonisolated func footballFinalBoxScoreIsComplete(_ payload: [String: Any], allowExtraAthleteRows: Bool = false) -> Bool {
    guard let header = payload["header"] as? [String: Any],
          let competition = (header["competitions"] as? [[String: Any]])?.first,
          let status = competition["status"] as? [String: Any],
          let type = status["type"] as? [String: Any], type["state"] as? String == "post",
          let box = payload["boxscore"] as? [String: Any],
          let teams = box["players"] as? [[String: Any]], teams.count == 2 else { return false }
    for team in teams {
        let groups = team["statistics"] as? [[String: Any]] ?? []
        for (name, label) in [("passing", "C/ATT"), ("rushing", "CAR"), ("receiving", "REC")] {
            guard let group = groups.first(where: { ($0["name"] as? String ?? $0["type"] as? String) == name }),
                  let labels = group["labels"] as? [String], let index = labels.firstIndex(of: label),
                  let totals = group["totals"] as? [String],
                  let rows = group["athletes"] as? [[String: Any]] else { return false }
            func count(_ values: [String]) -> Double? {
                guard values.indices.contains(index) else { return nil }
                let raw = label == "C/ATT" ? values[index].split(separator: "/").last.map(String.init) : values[index]
                guard let raw, let number = Double(raw), number.isFinite else { return nil }
                return number
            }
            // A team with zero completions (Air Force 0/1 at NIU, Oct 10
            // 2026) has an EMPTY receiving block — no totals, no rows. That's
            // a complete box with nothing in it, not a missing one; treating
            // it as incomplete froze every CFB Best Ball league's week 6.
            if totals.isEmpty && rows.isEmpty { continue }
            guard let total = count(totals) else { return false }
            var sum = 0.0
            for row in rows {
                guard let stats = row["stats"] as? [String], let value = count(stats) else { return false }
                sum += value
            }
            // CFB occasionally lists an athlete under both an old and a new
            // ESPN ID (Akron's Marcel Williams, Sep 5, 2026). Such extra rows
            // must not block every league; missing participation still does.
            guard allowExtraAthleteRows ? sum >= total : sum == total else { return false }
        }
    }
    return true
}

// MARK: - NFL DFS Slate Provider

/// Simple in-memory cache for NFL slates (mirrors UFCSlateCache pattern)
private final class NFLSlateCache {
    static let shared = NFLSlateCache()
    private var cached: DFSSlate?
    private var cachedAt: Date?

    func get() -> DFSSlate? {
        guard let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < 300 else { return nil }
        return cached
    }

    func set(_ slate: DFSSlate) {
        cached = slate
        cachedAt = Date()
    }
}

nonisolated struct ESPNNFLDFSSlateProvider: DFSSlateProvider {
    private let session: URLSession

    private static let nflDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let value = try container.singleValueContainer().decode(String.self)
            let formatters: [DateFormatter] = [
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"; return f }(),
            ]
            for formatter in formatters {
                if let date = formatter.date(from: value) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported NFL date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    @concurrent func fetchSlate() async throws -> DFSSlate {
        if !DFSSlateDateScope.isExplicit, let cached = NFLSlateCache.shared.get() {
            return cached
        }

        // Start fetching real DraftKings salaries in parallel with ESPN data
        async let dkShowdownSalariesTask = RotoGrindersSalaryProvider.shared.fetchAllShowdownSalaries(sport: "nfl")

        // 1. Fetch NFL events (games) across the relevant date window
        let events = try await fetchNFLEvents()
        guard !events.isEmpty else {
            throw NSError(domain: "NFLDFS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No NFL games found"])
        }

        // 2. Build included games and collect team references
        var includedGames: [DFSSlateGame] = []
        var teamRefs: [(id: String, abbreviation: String, displayName: String, gameID: String)] = []
        var seenTeamIDs = Set<String>()

        for event in events {
            guard let competition = event.competitions.first else { continue }
            let state = competition.status.type.state
            let startTime = event.date

            var awayAbbrev = ""
            var homeAbbrev = ""

            for competitor in competition.competitors {
                let teamID = competitor.team.id
                let teamAbbrev = competitor.team.abbreviation
                let teamName = competitor.team.displayName ?? competitor.team.shortDisplayName ?? teamAbbrev

                if competitor.homeAway == "away" { awayAbbrev = teamAbbrev }
                else { homeAbbrev = teamAbbrev }

                if !seenTeamIDs.contains(teamID) {
                    seenTeamIDs.insert(teamID)
                    teamRefs.append((id: teamID, abbreviation: teamAbbrev, displayName: teamName, gameID: event.id))
                }
            }

            includedGames.append(DFSSlateGame(
                id: event.id,
                awayTeam: awayAbbrev,
                homeTeam: homeAbbrev,
                startTime: startTime,
                state: state
            ))
        }

        let carryOverIDs: Set<String> = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/New_York")!
            func slateDay(_ date: Date) -> Date { cal.startOfDay(for: date.addingTimeInterval(-4 * 3600)) }
            guard let latest = events.map({ slateDay($0.date) }).max() else { return [] }
            return Set(events.filter { slateDay($0.date) < latest }.map(\.id))
        }()
        let slateDate = events.first(where: { !carryOverIDs.contains($0.id) })?.date ?? events.first!.date
        let currentDayGames = includedGames.filter { !carryOverIDs.contains($0.id) }
        async let classicSlateTask = RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: currentDayGames, date: slateDate, session: session
        )

        async let perGameShowdownTask = withTaskGroup(of: (String, [String: Int]).self) { group in
            for game in includedGames where !carryOverIDs.contains(game.id) {
                group.addTask {
                    let prices = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
                        sport: "nfl", awayHashtag: game.awayTeam, homeHashtag: game.homeTeam,
                        startTime: game.startTime, session: self.session)
                    return (game.id, prices)
                }
            }
            var prices: [String: [String: Int]] = [:]
            for await (id, board) in group where !board.isEmpty { prices[id] = board }
            return prices
        }

        // Depth charts are independent of pricing and production. Fetch once
        // per team, then attach roles after salary constructors have run.
        async let depthChartsTask: [String: NFLDFSDepthChart] = withTaskGroup(of: (String, NFLDFSDepthChart?).self) { group in
            for team in teamRefs {
                group.addTask {
                    guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/teams/\(team.id)/depthcharts"),
                          let (data, response) = try? await session.data(from: url),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return (team.abbreviation, nil) }
                    return (team.abbreviation, NFLDFSDepthChart.parse(data))
                }
            }
            var charts: [String: NFLDFSDepthChart] = [:]
            for await (team, chart) in group { if let chart { charts[team] = chart } }
            return charts
        }

        // 3. Fetch team ratings (stats) in parallel for FPPG calculation
        let allRatings: [String: [String: (fppg: Double, gamesPlayed: Int)]] = await withTaskGroup(of: (String, [String: (fppg: Double, gamesPlayed: Int)]).self) { group in
            for team in teamRefs {
                group.addTask {
                    let ratings = await self.fetchNFLRatings(teamID: team.id)
                    return (team.id, ratings)
                }
            }
            var results: [String: [String: (fppg: Double, gamesPlayed: Int)]] = [:]
            for await (teamID, ratings) in group {
                results[teamID] = ratings
            }
            return results
        }

        // 4. Fetch team rosters in parallel and build player pool
        var allPlayers: [DFSPlayer] = await withTaskGroup(of: [DFSPlayer].self) { group in
            for team in teamRefs {
                let ratings = allRatings[team.id] ?? [:]
                group.addTask {
                    return await self.fetchNFLRoster(
                        teamID: team.id,
                        teamAbbreviation: team.abbreviation,
                        teamDisplayName: team.displayName,
                        gameID: team.gameID,
                        ratings: ratings
                    )
                }
            }
            var players: [DFSPlayer] = []
            for await roster in group {
                players.append(contentsOf: roster)
            }
            return players
        }

        guard !allPlayers.isEmpty else {
            throw NSError(domain: "NFLDFS", code: 2, userInfo: [NSLocalizedDescriptionKey: "No NFL players available"])
        }
        // (recency stamped after salary application below)

        // 4.5 PRESEASON recency: participation is sticky week to week —
        // the guys who played last week's preseason game play this week,
        // and the resting starters keep resting. DK preseason pricing is
        // name-driven and unreliable (an Aug 2026 slate's 7 most expensive
        // players ALL sat), so mark who actually appeared in each team's
        // most recent completed game within 14 days and let the bot
        // weighting fade everyone else. August only — in the regular
        // season a missed week means injury/bye, not a rest pattern.
        var recentParticipants = Set<String>()
        var teamsWithRecency = Set<String>()
        let month = Calendar.current.component(.month, from: Date())
        if month == 8 {
            let participantsByTeam: [(String, Set<String>)] = await withTaskGroup(of: (String, Set<String>).self) { group in
                for team in teamRefs {
                    group.addTask {
                        let ids = await self.fetchRecentGameParticipants(teamID: team.id)
                        return (team.abbreviation, ids)
                    }
                }
                var out: [(String, Set<String>)] = []
                for await pair in group { out.append(pair) }
                return out
            }
            for (abbr, ids) in participantsByTeam where !ids.isEmpty {
                teamsWithRecency.insert(abbr)
                recentParticipants.formUnion(ids)
            }
            if !teamsWithRecency.isEmpty {
                print("[NFL-DFS] Preseason recency: \(recentParticipants.count) recent participants across \(teamsWithRecency.sorted())")
            }
        }

        // Only the exact classic slate supplies Main prices. Missing players
        // remain unavailable instead of receiving projection-calibrated prices.
        let classic = await classicSlateTask
        let classicGames = classic.flatMap { NFLClassicPricing.mainScope(in: currentDayGames, matching: $0.games) } ?? []
        var dkShowdownSalaries = await dkShowdownSalariesTask
        // ESPN's site roster omits real, DK-priced players (Trey McBride
        // once; Broncos depth on the DEN @ KC showdown). Let DK's priced
        // list say who's missing and resolve each by ESPN search.
        let gapFill = await supplementMissingDKContributors(
            into: allPlayers, teamRefs: teamRefs, showdownSalaries: dkShowdownSalaries
        )
        if !gapFill.added.isEmpty {
            allPlayers.append(contentsOf: gapFill.added)
            dkShowdownSalaries.merge(gapFill.showdownSeeds) { a, _ in a }
        }
        let finalPlayers: [DFSPlayer]
        var showdownOnlyDay = false
        var showdownOnlyPlayers: [DFSPlayer] = []
        let classicGameIDs = Set(classicGames.map(\.id))
        if let classic {
            let mainPlayers = allPlayers.filter { classicGameIDs.contains($0.gameID ?? "") }
            let priced = NFLClassicPricing.pricedPlayers(mainPlayers, salaries: classic.salaries)
            guard priced.count >= 9,
                  classicGameIDs.allSatisfy({ id in priced.contains { $0.gameID == id } }) else {
                throw NSError(domain: "NFLDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's NFL slate"])
            }
            // Games outside the matched classic scope retain their separate
            // showdown pools; Main uses only its published game set.
            finalPlayers = priced + allPlayers.filter { !classicGameIDs.contains($0.gameID ?? "") }
            // Players DK prices only in a game's showdown (kickers, and
            // anyone the classic slate omits) still belong in that game's
            // single-game pool — never in the main pool.
            let pricedIDs = Set(priced.map(\.id))
            showdownOnlyPlayers = mainPlayers.filter { player in
                !pricedIDs.contains(player.id)
                    && (player.position == "K" || RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: dkShowdownSalaries) != nil)
            }
            print("[NFL-DFS] DK classic slate \(classic.id): \(priced.count) exact salaries, \(mainPlayers.count - priced.count) unlisted players excluded, \(showdownOnlyPlayers.count) kept for showdowns only")
        } else if !dkShowdownSalaries.isEmpty {
            // Showdown-only day (Monday/Thursday night): DK runs no classic
            // slate, so the classic feed is empty — price the pool from the
            // showdown feed instead of throwing the whole tab into
            // "Waiting for salary data" until Sunday.
            var priced = 0
            finalPlayers = allPlayers.compactMap { player in
                if carryOverIDs.contains(player.gameID ?? "") { return player }
                guard let sd = RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: dkShowdownSalaries) else { return nil }
                priced += 1
                var matched = DFSPlayer(
                    id: player.id, name: player.name, team: player.team,
                    position: player.position, salary: sd,
                    projectedPoints: player.projectedPoints,
                    gameID: player.gameID, injuryStatus: player.injuryStatus
                )
                matched.isConfirmedActive = true
                return matched
            }
            guard priced >= 12 else {
                throw NSError(domain: "NFLDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's NFL slate"])
            }
            showdownOnlyDay = true
            print("[NFL-DFS] Showdown-only day: no DK classic slate — \(priced) players priced from the showdown feed")
            let unpriced = allPlayers.filter { p in !carryOverIDs.contains(p.gameID ?? "") && !finalPlayers.contains { $0.id == p.id } }
            print("[NFL-DFS] Showdown-only day: roster players without a DK price: \(unpriced.map { "\($0.name) (\($0.team) \($0.position))" }.joined(separator: ", "))")
        } else {
            throw NSError(domain: "NFLDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's NFL slate"])
        }

        var sortedPlayers = finalPlayers.sorted(by: { $0.salary > $1.salary })
        // Stamp preseason recency: playedRecently only means something for
        // teams whose previous game we could actually read.
        if !recentParticipants.isEmpty {
            sortedPlayers = sortedPlayers.map { player in
                var p = player
                if teamsWithRecency.contains(player.team) {
                    let athleteID = player.id.replacingOccurrences(of: "nfl-", with: "")
                    p.playedRecently = recentParticipants.contains(athleteID)
                }
                return p
            }
        }

        let depthCharts = await depthChartsTask
        // Snapshot the same pregame depth for both boards. A live injury
        // must never promote a backup during settlement.
        let depthTime = Date()
        let pregameIDs = Set(includedGames.filter { $0.startTime > depthTime && $0.state == "pre" }.map(\.id))
        let activeRanks = depthCharts.mapValues { $0.ranks(excludingUnavailable: true) }
        let fullRanks = depthCharts.mapValues { $0.ranks(excludingUnavailable: false) }
        func withDepth(_ player: DFSPlayer) -> DFSPlayer {
            var ranked = player
            let ranks = pregameIDs.contains(player.gameID ?? "") ? activeRanks : fullRanks
            if let team = ranks[player.team] { ranked.nflDepthRank = team[player.id] ?? 0 }
            return ranked
        }
        sortedPlayers = sortedPlayers.map(withDepth)
        // Sunday showdown additions bypass classic pricing. They still need
        // their own role before the pool and pregame manifest are built.
        showdownOnlyPlayers = showdownOnlyPlayers.map(withDepth)

        let perGameShowdown = await perGameShowdownTask
        let estimatedGames = includedGames.filter { perGameShowdown[$0.id] == nil && !carryOverIDs.contains($0.id) }
        let estimatedIDs = Set(estimatedGames.map(\.id))
        let estimatedPlayers = (sortedPlayers + showdownOnlyPlayers).filter { estimatedIDs.contains($0.gameID ?? "") }
        // DK's published FPPG is preferable to a salary-implied projection.
        // Reuse the averages cache the builder uses; ESPN production is the
        // fallback when DK has no average for a player or the board is offline.
        let dkAverages = await DFSAveragePointsProvider.shared.averages(sport: "NFL", players: estimatedPlayers, games: estimatedGames)
        var seasonAverages: [String: Double] = [:]
        let teamIDs = Dictionary(teamRefs.map { ($0.abbreviation, $0.id) }, uniquingKeysWith: { first, _ in first })
        for player in estimatedPlayers {
            let athleteID = player.id.replacingOccurrences(of: "nfl-", with: "")
            if let teamID = teamIDs[player.team], let rating = allRatings[teamID]?[athleteID] {
                seasonAverages[player.id] = rating.fppg
            }
        }
        seasonAverages.merge(dkAverages) { _, published in published }

        // 6. Build tournaments using shared builder
        let tournamentID = "nfl-\(DFSSlateDateScope.tournamentKey(dateKey(for: slateDate)))"
        let isSingleGame = includedGames.count == 1

        // Sunday-style afternoon windows still follow the 4pm games.
        // Main's actual scope comes from its published classic board: a
        // holiday board can include primetime alongside its daytime games.
        var etCal = Calendar(identifier: .gregorian)
        etCal.timeZone = TimeZone(identifier: "America/New_York")!
        func kickHourET(_ game: DFSSlateGame) -> Double {
            let comps = etCal.dateComponents([.hour, .minute], from: game.startTime)
            return Double(comps.hour ?? 0) + Double(comps.minute ?? 0) / 60.0
        }
        // Main = the 1pm + 4pm windows ONLY, like DK: morning international
        // games (9:30am ET London/Germany kicks) and primetime (SNF,
        // 6:30pm ET onward) are both excluded — each still gets its own
        // single-game showdown. Afternoon Only = strictly the 4:05/4:25
        // window (>= 3pm and < 6:30pm).
        let dayGames = includedGames.filter { kickHourET($0) >= 12.0 && kickHourET($0) < 18.5 }
        let afternoonGames = dayGames.filter { kickHourET($0) >= 15.0 }
        // Main keeps the exact games used to select its DraftKings prices,
        // including when every current game belongs to that same window.
        var mainWindow: [String]? = classic == nil ? nil : classicGames.map(\.id)
        // A carry-over live game never joins Main (e.g. SNF still on after
        // midnight with MNF loaded): scope Main to the slate's own games.
        if !carryOverIDs.isEmpty, mainWindow == nil {
            mainWindow = includedGames.filter { !carryOverIDs.contains($0.id) }.map(\.id)
        }
        var windowSlates: [DFSWindowSlate] = []
        if afternoonGames.count >= 2, afternoonGames.count < dayGames.count {
            windowSlates.append(DFSWindowSlate(token: "aft", title: "Afternoon Only", gameIDs: afternoonGames.map(\.id)))
        }

        let (tournaments, sgPlayers) = buildMultiTournamentSlate(
            baseID: tournamentID,
            league: "NFL",
            mainSalaryCap: 50000,
            mainLineupSize: 9,
            // DK Classic layout — enforced per-slot by the lineup builder
            // and the bot drafter (FLEX = RB/WR/TE only).
            mainRosterSlots: ["QB", "RB", "RB", "WR", "WR", "WR", "TE", "FLEX", "DST"],
            isSingleGameSlate: isSingleGame,
            includedGames: includedGames,
            mainPlayers: sortedPlayers,
            perGameShowdownSalaries: perGameShowdown,
            nflSeasonAverages: seasonAverages,
            mainWindowGameIDs: mainWindow,
            sgExcludedGameIDs: carryOverIDs,
            windowSlates: windowSlates,
            buildMainSlate: !showdownOnlyDay,
            showdownOnlyPlayers: showdownOnlyPlayers
        )
        guard !tournaments.isEmpty else {
            throw NSError(domain: "NFLDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's NFL slate"])
        }

        let slate = DFSSlate(
            tournaments: tournaments,
            includedGames: includedGames,
            players: sortedPlayers,
            singleGamePlayers: sgPlayers,
            realShowdownGameIDs: Set(perGameShowdown.keys)
        )
        if !DFSSlateDateScope.isExplicit { NFLSlateCache.shared.set(slate) }
        return slate
    }

    /// Athlete ids who recorded ANY box-score line in the team's most
    /// recent completed game within 14 days. Empty when no recent game
    /// (preseason week 1) — callers must treat that as "no signal".
    private func fetchRecentGameParticipants(teamID: String) async -> Set<String> {
        guard let schedURL = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/teams/\(teamID)/schedule"),
              let (data, resp) = try? await session.data(from: schedURL),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return [] }

        let iso = ISO8601DateFormatter()
        let fallbackFormatter = DateFormatter()
        fallbackFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        fallbackFormatter.timeZone = TimeZone(identifier: "UTC")
        fallbackFormatter.locale = Locale(identifier: "en_US_POSIX")

        var bestEvent: (id: String, date: Date)?
        let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)
        for event in events {
            guard let eventID = event["id"] as? String,
                  let dateStr = event["date"] as? String,
                  let date = iso.date(from: dateStr) ?? fallbackFormatter.date(from: dateStr) else { continue }
            let state = (((event["competitions"] as? [[String: Any]])?.first?["status"] as? [String: Any])?["type"] as? [String: Any])?["state"] as? String
            guard state == "post", date > cutoff, date < Date() else { continue }
            if bestEvent == nil || date > bestEvent!.date {
                bestEvent = (eventID, date)
            }
        }
        guard let game = bestEvent,
              let sumURL = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=\(game.id)"),
              let (sumData, sumResp) = try? await session.data(from: sumURL),
              let sumHttp = sumResp as? HTTPURLResponse, (200..<300).contains(sumHttp.statusCode),
              let sumJSON = try? JSONSerialization.jsonObject(with: sumData) as? [String: Any],
              let box = sumJSON["boxscore"] as? [String: Any],
              let teams = box["players"] as? [[String: Any]] else { return [] }

        var participants = Set<String>()
        for team in teams {
            for group in (team["statistics"] as? [[String: Any]]) ?? [] {
                for entry in (group["athletes"] as? [[String: Any]]) ?? [] {
                    if let ath = entry["athlete"] as? [String: Any],
                       let id = ath["id"] as? String {
                        participants.insert(id)
                    }
                }
            }
        }
        return participants
    }

    // MARK: - Fetch NFL Events

    /// Fetch NFL events across a wide date window (Thu/Sun/Mon game scheduling).
    /// Prefers live events, then upcoming (nearest date first), then recent post.
    private func fetchNFLEvents() async throws -> [NFLScoreboardEvent] {
        if DFSSlateDateScope.isExplicit {
            let data = try await DFSSlateDateScope.scoreboards(path: "football/nfl/scoreboard", session: session)
            let events = try data.flatMap { try Self.nflDecoder.decode(NFLScoreboardResponse.self, from: $0).events }
            return DFSSlateDateScope.events(events, id: { $0.id }, date: { $0.date })
                .sorted { $0.date < $1.date }
        }
        let calendar = Calendar.current
        // NFL games span Thu-Mon: check -2 to +7 days
        let datesToCheck = (-2...7).compactMap { calendar.date(byAdding: .day, value: $0, to: Date()) }
        let dateStrings = datesToCheck.map { dateKey(for: $0) }

        // Fetch all scoreboards in parallel
        let scoreboards: [NFLScoreboardResponse] = await withTaskGroup(of: NFLScoreboardResponse?.self) { group in
            for dk in dateStrings {
                group.addTask {
                    guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard?dates=\(dk)") else { return nil }
                    guard let (data, response) = try? await self.session.data(from: url),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
                    return try? Self.nflDecoder.decode(NFLScoreboardResponse.self, from: data)
                }
            }
            var results: [NFLScoreboardResponse] = []
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }

        // Collect and deduplicate all events
        var allEvents: [NFLScoreboardEvent] = []
        for sb in scoreboards {
            allEvents.append(contentsOf: sb.events)
        }
        var seenIDs = Set<String>()
        allEvents = allEvents.filter { seenIDs.insert($0.id).inserted }

        // Categorize events by state
        var liveEvents: [NFLScoreboardEvent] = []
        var preEvents: [NFLScoreboardEvent] = []
        var postEvents: [NFLScoreboardEvent] = []

        for event in allEvents {
            guard let comp = event.competitions.first else { continue }
            let state = comp.status.type.state
            switch state {
            case "in":
                liveEvents.append(event)
            case "pre":
                preEvents.append(event)
            case "post":
                postEvents.append(event)
            default:
                break
            }
        }

        // A live game still running past midnight (TNF at 12:05am Friday)
        // must not pin the tab to yesterday when a later day already has
        // upcoming games; yesterday's contests settle via the past sweep.
        // "Stale" is judged on the 4 AM ET slate day, not local midnight:
        // the Labor Day Monday FSU–SMU game was still in the 4th quarter
        // at 12:22 AM, local midnight called it yesterday's game, the tab
        // pivoted to Friday's slate, the salary gate (Friday's prices vs a
        // Monday pool) threw, and the live contest sat on a shimmer.
        var staleCal = Calendar(identifier: .gregorian)
        staleCal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        func slateDayForStale(_ d: Date) -> Date { staleCal.startOfDay(for: d.addingTimeInterval(-4 * 3600)) }
        let todayStart = slateDayForStale(Date())
        let liveIsStale = !liveEvents.isEmpty
            && liveEvents.allSatisfy { slateDayForStale($0.date) < todayStart }
            && preEvents.contains { slateDayForStale($0.date) >= todayStart }
        // Carry-over (see NCAAFBDFSData): a still-live game from the previous
        // day rides along after the upcoming day's games.
        // Carry-over: until the 4am ET slate rollover, the previous slate
        // day's games (live AND final) ride along with tomorrow's slate so
        // that day's contests keep their pools, box scores, and lock times.
        // Carrying only still-live games left every finished game behind —
        // Active Contests read 0.0 and the contest view couldn't build.
        var etCal = Calendar(identifier: .gregorian)
        etCal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        func slateDayET(_ d: Date) -> Date { etCal.startOfDay(for: d.addingTimeInterval(-4 * 3600)) }
        let currentSlateDay = slateDayET(Date())
        let previousDayEvents = allEvents.filter { slateDayET($0.date) == currentSlateDay }
        func withCarryOver(_ chosen: [NFLScoreboardEvent]) -> [NFLScoreboardEvent] {
            guard let day = chosen.first.map({ slateDayET($0.date) }), day > currentSlateDay else { return chosen }
            let chosenIDs = Set(chosen.map(\.id))
            let carry = previousDayEvents.filter { !chosenIDs.contains($0.id) }
            if !carry.isEmpty { print("[NFL-DFS] Carrying over \(carry.count) game(s) from the current slate day (until 4am ET)") }
            return chosen + carry
        }
        let carryOver: [NFLScoreboardEvent] = []
        if liveIsStale {
            print("[NFL-DFS] Live game(s) from a previous day still running — showing the upcoming day (+\(carryOver.count) carry-over live)")
        }

        // Pick the best game day cluster
        // If there are live games, include them plus same-day pre/post games
        if !liveEvents.isEmpty, !liveIsStale {
            let liveDay = calendar.startOfDay(for: liveEvents.first!.date)
            let sameDayPre = preEvents.filter { calendar.startOfDay(for: $0.date) == liveDay }
            let sameDayPost = postEvents.filter { calendar.startOfDay(for: $0.date) == liveDay }
            let combined = liveEvents + sameDayPre + sameDayPost
            print("[NFL-DFS] Found \(combined.count) events (live day): \(liveEvents.count) live, \(sameDayPre.count) pre, \(sameDayPost.count) post")
            return combined.sorted { $0.date < $1.date }
        }

        // No live games (or only stale ones): pick nearest upcoming game day
        if !preEvents.isEmpty {
            let sorted = preEvents.filter { !liveIsStale || calendar.startOfDay(for: $0.date) >= todayStart }.sorted { $0.date < $1.date }
            let nearestDay = calendar.startOfDay(for: sorted.first!.date)
            let sameDayPre = sorted.filter { calendar.startOfDay(for: $0.date) == nearestDay }
            let sameDayPost = postEvents.filter { calendar.startOfDay(for: $0.date) == nearestDay }
            let combined = sameDayPre + sameDayPost
            print("[NFL-DFS] Found \(combined.count) upcoming events for \(dateKey(for: nearestDay))")
            return withCarryOver(combined.sorted { $0.date < $1.date })
        }

        // All games finished: show most recent completed day
        if !postEvents.isEmpty {
            let sorted = postEvents.sorted { $0.date > $1.date }
            let recentDay = calendar.startOfDay(for: sorted.first!.date)
            let sameDayPost = sorted.filter { calendar.startOfDay(for: $0.date) == recentDay }
            print("[NFL-DFS] Found \(sameDayPost.count) recent post events for \(dateKey(for: recentDay))")
            return sameDayPost.sorted { $0.date < $1.date }
        }

        return []
    }

    // MARK: - Fetch NFL Roster

    /// Fetch roster for a single NFL team and build DFSPlayer entries.
    /// Returns top 12 players per team (starters + key reserves) plus a synthetic DEF player.
    /// Core-API roster fallback: `seasons/{year}/teams/{id}/athletes` lists
    /// athlete refs; each is fetched (12 at a time) for id/name/position.
    private func fetchNFLCoreAthletes(teamID: String) async -> [(id: String, name: String, position: String, injuryStatus: String?)] {
        let year = Calendar.current.component(.year, from: Date())
        guard let listURL = URL(string: "https://sports.core.api.espn.com/v2/sports/football/leagues/nfl/seasons/\(year)/teams/\(teamID)/athletes?limit=200"),
              let (data, response) = try? await session.data(from: listURL),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        let refs = items.compactMap { ($0["$ref"] as? String)?.replacingOccurrences(of: "http://", with: "https://") }
        var out: [(id: String, name: String, position: String, injuryStatus: String?)] = []
        for chunk in stride(from: 0, to: refs.count, by: 12).map({ Array(refs[$0..<min($0 + 12, refs.count)]) }) {
            let fetched: [(id: String, name: String, position: String, injuryStatus: String?)] = await withTaskGroup(of: (id: String, name: String, position: String, injuryStatus: String?)?.self) { group in
                for ref in chunk {
                    group.addTask {
                        guard let url = URL(string: ref),
                              let (d, r) = try? await self.session.data(from: url),
                              let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode),
                              let a = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                              let id = a["id"] as? String ?? (a["id"] as? Int).map(String.init) else { return nil }
                        let rawPos = ((a["position"] as? [String: Any])?["abbreviation"] as? String) ?? ""
                        let pos = self.mapNFLPosition(rawPos)
                        guard self.isRelevantNFLPosition(pos) else { return nil }
                        let name = (a["displayName"] as? String) ?? (a["fullName"] as? String) ?? "Player"
                        let statusType = (a["status"] as? [String: Any])?["type"] as? String
                        return (id: id, name: name, position: pos, injuryStatus: self.mapNFLInjuryStatus(nil, athleteStatus: statusType))
                    }
                }
                var acc: [(id: String, name: String, position: String, injuryStatus: String?)] = []
                for await e in group { if let e { acc.append(e) } }
                return acc
            }
            out.append(contentsOf: fetched)
        }
        return out
    }

    /// DK-priced players who matched nobody on the ESPN rosters, resolved one
    /// search request each. Returns the players to add plus showdown-salary
    /// seeds keyed by ESPN's spelling ("Nathan Carter" for DK's "Nate Carter")
    /// so the single-game pool prices them without a second name miss.
    private func supplementMissingDKContributors(
        into players: [DFSPlayer],
        teamRefs: [(id: String, abbreviation: String, displayName: String, gameID: String)],
        showdownSalaries: [String: Int]
    ) async -> (added: [DFSPlayer], showdownSeeds: [String: Int]) {
        let priced = await RotoGrindersSalaryProvider.shared.fetchPricedEntries(sport: "nfl")
        guard !priced.isEmpty else { return ([], [:]) }
        func teamKey(_ t: String) -> String {
            switch t.uppercased() {
            case "WAS", "WSH": return "WSH"
            case "JAC", "JAX": return "JAX"
            case "LA", "LAR": return "LAR"
            default: return t.uppercased()
            }
        }
        let refByKey = Dictionary(teamRefs.map { (teamKey($0.abbreviation), $0) }, uniquingKeysWith: { a, _ in a })
        var known = Set<String>()
        for p in players {
            let n = RotoGrindersSalaryProvider.normalizeName(p.name)
            known.insert(n); known.insert(RotoGrindersSalaryProvider.stripNameSuffix(n))
        }
        let missing = priced
            .filter { $0.position != "DST" && $0.position != "D" }
            .filter { refByKey[teamKey($0.team)] != nil }
            .filter { !known.contains($0.normalizedName) && !known.contains(RotoGrindersSalaryProvider.stripNameSuffix($0.normalizedName)) }
            .sorted { $0.salary > $1.salary }
            .prefix(40)
        guard !missing.isEmpty else { return ([], [:]) }

        let results: [(DFSPlayer, String, Int?)] = await withTaskGroup(of: (DFSPlayer, String, Int?)?.self) { group in
            for entry in missing {
                guard let ref = refByKey[teamKey(entry.team)] else { continue }
                group.addTask {
                    guard let hit = await self.searchNFLAthlete(name: entry.name, teamID: ref.id) else { return nil }
                    var p = DFSPlayer(
                        id: "nfl-\(hit.id)", name: hit.name, team: ref.abbreviation,
                        position: entry.position.isEmpty ? "WR" : entry.position,
                        salary: entry.salary, projectedPoints: 0,
                        gameID: ref.gameID, injuryStatus: nil
                    )
                    p.isConfirmedActive = true
                    let sd = RotoGrindersSalaryProvider.lookupSalary(espnName: entry.name, in: showdownSalaries)
                    return (p, RotoGrindersSalaryProvider.normalizeName(hit.name), sd)
                }
            }
            var acc: [(DFSPlayer, String, Int?)] = []
            for await r in group { if let r { acc.append(r) } }
            return acc
        }
        var seeds: [String: Int] = [:]
        for (_, key, sd) in results { if let sd, showdownSalaries[key] == nil { seeds[key] = sd } }
        let existingIDs = Set(players.map(\.id))
        let added = results.map(\.0).filter { !existingIDs.contains($0.id) }
        if !added.isEmpty {
            print("[NFL-DFS] Roster gap filled via ESPN search: \(added.map { "\($0.name) (\($0.team) \($0.position) \($0.salary))" }.joined(separator: ", "))")
        }
        return (added, seeds)
    }

    /// ESPN site search: one request resolves a player by name; accept only
    /// NFL hits whose team relationship matches `teamID`.
    private func searchNFLAthlete(name: String, teamID: String) async -> (id: String, name: String)? {
        var comps = URLComponents(string: "https://site.web.api.espn.com/apis/common/v3/search")
        comps?.queryItems = [
            URLQueryItem(name: "query", value: name),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "type", value: "player")
        ]
        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return nil }
        for item in items {
            guard (item["league"] as? String) == "nfl",
                  let id = item["id"] as? String,
                  let displayName = item["displayName"] as? String else { continue }
            let teams = (item["teamRelationships"] as? [[String: Any]]) ?? []
            let onTeam = teams.contains { (($0["core"] as? [String: Any])?["id"] as? String) == teamID }
            guard onTeam else { continue }
            return (id, displayName)
        }
        return nil
    }

    private func fetchNFLRoster(
        teamID: String,
        teamAbbreviation: String,
        teamDisplayName: String,
        gameID: String,
        ratings: [String: (fppg: Double, gamesPlayed: Int)]
    ) async -> [DFSPlayer] {
        let urlString = "https://site.api.espn.com/apis/site/v2/sports/football/nfl/teams/\(teamID)/roster"
        guard let url = URL(string: urlString) else { return [] }

        var siteData: Data? = nil
        if let (data, response) = try? await session.data(from: url),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            siteData = data
        } else {
            print("[NFL-DFS] Failed to fetch roster for team \(teamAbbreviation) (\(teamID)) — trying core API")
        }

        // Parse roster -- ESPN NFL roster groups athletes by position category
        let athletes: [(id: String, name: String, position: String, injuryStatus: String?)]
        if siteData == nil {
            // ESPN's site roster 404s for individual teams at times (Arizona,
            // Sep 5 2026). The core API's per-team athlete list still serves.
            athletes = await fetchNFLCoreAthletes(teamID: teamID)
            if athletes.isEmpty { return [] }
        } else if let data = siteData,
                  let rosterResponse = try? JSONDecoder().decode(NFLRosterResponse.self, from: data),
                  let groups = rosterResponse.athletes {
            // Grouped format: athletes is an array of position groups with items
            var parsed: [(id: String, name: String, position: String, injuryStatus: String?)] = []
            for group in groups {
                guard let items = group.items else { continue }
                for athlete in items {
                    let pos = athlete.position?.abbreviation ?? mapNFLGroupPosition(group.position)
                    guard isRelevantNFLPosition(mapNFLPosition(pos)) else { continue }
                    let name = athlete.displayName ?? athlete.fullName ?? "Player"
                    let injury = mapNFLInjuryStatus(athlete.injuries?.first?.status, athleteStatus: athlete.status?.type)
                    parsed.append((id: athlete.id, name: name, position: mapNFLPosition(pos), injuryStatus: injury))
                }
            }
            athletes = parsed
        } else if let data = siteData, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // Handle alternative formats (flat array or nested items)
            athletes = parseNFLRosterJSON(json)
        } else {
            print("[NFL-DFS] Could not parse roster for team \(teamAbbreviation)")
            return []
        }

        // Build DFSPlayer entries for individual players
        var players: [DFSPlayer] = []
        for athlete in athletes {
            let rating = ratings[athlete.id]
            let fppg = rating?.fppg ?? 0.0
            let gamesPlayed = rating?.gamesPlayed ?? 0
            let salary = estimateNFLSalary(position: athlete.position, fppg: fppg, athleteID: athlete.id)
            let projection = projectNFLPoints(position: athlete.position, fppg: fppg, salary: salary, athleteID: athlete.id)

            players.append(DFSPlayer(
                id: "nfl-\(athlete.id)",
                name: athlete.name,
                team: teamAbbreviation,
                position: athlete.position,
                salary: salary,
                projectedPoints: projection,
                gameID: gameID,
                injuryStatus: athlete.injuryStatus,
                gamesPlayed: gamesPlayed
            ))
        }

        // Add synthetic DEF player for the team defense
        let defFPPG = estimateTeamDefenseFPPG(ratings: ratings)
        let defSalary = estimateNFLSalary(position: "DST", fppg: defFPPG, athleteID: "def-\(teamAbbreviation)")
        let defProjection = projectNFLPoints(position: "DST", fppg: defFPPG, salary: defSalary, athleteID: "def-\(teamAbbreviation)")

        players.append(DFSPlayer(
            id: "nfl-def-\(teamAbbreviation)",
            name: teamDisplayName,
            team: teamAbbreviation,
            position: "DST",
            salary: defSalary,
            projectedPoints: defProjection,
            gameID: gameID
        ))

        // Trim per POSITION, not by a flat projection cut — a plain
        // top-12 kept QBs/RBs/WRs and cut every TE (and the DST) on most
        // teams, leaving the TE/DST slots unfillable. Caps roughly match
        // a DK slate's per-team depth.
        players.sort { $0.projectedPoints > $1.projectedPoints }
        // DK-slate-like depth. QB 4, not 2 — preseason teams rotate 3-4
        // QBs and the tighter cap cut real DK-priced passers (Mendoza).
        // Showdown pools list everyone DK prices — KC carried 10 WRs and a
        // kicker on the DEN @ KC slate (Sep 14 2026); the old WR 9 / no-K
        // caps dropped Cyrus Allen ($4,000) and both kickers before pricing.
        let capsByPosition = ["QB": 4, "RB": 9, "WR": 12, "TE": 7, "K": 1, "DST": 1]
        var counts: [String: Int] = [:]
        var topPlayers: [DFSPlayer] = []
        for player in players {
            let cap = capsByPosition[player.position] ?? 0
            if (counts[player.position] ?? 0) < cap {
                topPlayers.append(player)
                counts[player.position, default: 0] += 1
            }
        }
        return topPlayers
    }

    // MARK: - Fetch NFL Ratings

    /// Fetch team athlete statistics and calculate FPPG based on DK scoring.
    /// Returns [athleteID: (fppg, gamesPlayed)]
    private func fetchNFLRatings(teamID: String) async -> [String: (fppg: Double, gamesPlayed: Int)] {
        let urlString = "https://site.api.espn.com/apis/site/v2/sports/football/nfl/teams/\(teamID)/athletes/statistics"
        guard let url = URL(string: urlString) else { return [:] }

        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [:] }
        return Self.seasonRatings(from: data)
    }

    static func seasonRatings(from data: Data) -> [String: (fppg: Double, gamesPlayed: Int)] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var playerStats: [String: [String: Double]] = [:]  // athleteID -> statName -> value
        var playerGames: [String: Int] = [:]

        // ESPN team statistics response has "categories" array, each with "labels" and "athletes"
        if let categories = json["categories"] as? [[String: Any]] {
            for category in categories {
                let categoryName = category["name"] as? String ?? ""
                guard let labels = category["labels"] as? [String],
                      let athletes = category["athletes"] as? [[String: Any]] else { continue }

                for athleteEntry in athletes {
                    guard let athleteID = athleteEntry["id"] as? String
                            ?? (athleteEntry["athlete"] as? [String: Any])?["id"] as? String else { continue }
                    guard let statsArr = athleteEntry["stats"] as? [String] else { continue }

                    if playerStats[athleteID] == nil { playerStats[athleteID] = [:] }

                    for (i, label) in labels.enumerated() where i < statsArr.count {
                        let statValue = statsArr[i]

                        if label == "C/ATT" {
                            // Parse completions/attempts like "250/400"
                            let parts = statValue.split(separator: "/")
                            if parts.count == 2 {
                                playerStats[athleteID]?["\(categoryName)_completions"] = Double(parts[0]) ?? 0
                                playerStats[athleteID]?["\(categoryName)_attempts"] = Double(parts[1]) ?? 0
                            }
                        } else if label == "GP" || label == "G" {
                            if let gp = Int(statValue) {
                                playerGames[athleteID] = max(playerGames[athleteID] ?? 0, gp)
                            }
                        } else {
                            playerStats[athleteID]?["\(categoryName)_\(label)"] = Double(statValue) ?? 0
                        }
                    }
                }
            }
        }

        // Current ESPN responses use results/leaders with named statistics.
        // Merge every category by athlete ID: a back's rushing and receiving
        // arrive in separate rows, sometimes repeated. Assignment avoids
        // double-counting the same season totals across leader categories.
        let keys = ["passingYards": "passing_YDS", "passingTouchdowns": "passing_TD",
                    "interceptions": "passing_INT", "rushingYards": "rushing_YDS",
                    "rushingTouchdowns": "rushing_TD", "receptions": "receiving_REC",
                    "receivingYards": "receiving_YDS", "receivingTouchdowns": "receiving_TD",
                    "fumblesLost": "fumbles_LOST", "passingFumblesLost": "fumbles_passLost",
                    "rushingFumblesLost": "fumbles_rushLost", "receivingFumblesLost": "fumbles_recLost",
                    "kickReturnFumblesLost": "fumbles_kickLost", "puntReturnFumblesLost": "fumbles_puntLost"]
        for result in json["results"] as? [[String: Any]] ?? [] {
            for leader in result["leaders"] as? [[String: Any]] ?? [] {
                guard let athlete = leader["athlete"] as? [String: Any], let id = athlete["id"] as? String else { continue }
                for section in leader["statistics"] as? [[String: Any]] ?? [] {
                    for stat in section["stats"] as? [[String: Any]] ?? [] {
                        guard let name = stat["name"] as? String, let value = stat["value"] as? Double, value.isFinite else { continue }
                        if name == "gamesPlayed" {
                            playerGames[id] = max(playerGames[id] ?? 0, Int(max(0, min(100, value))))
                        } else if let key = keys[name] {
                            playerStats[id, default: [:]][key] = value
                        }
                    }
                }
            }
        }

        // Calculate FPPG for each player using DK NFL scoring
        var results: [String: (fppg: Double, gamesPlayed: Int)] = [:]
        for (athleteID, stats) in playerStats {
            let gp = max(1, playerGames[athleteID] ?? 1)

            var totalPts = 0.0

            // Passing
            let passYards = stats["passing_YDS"] ?? 0
            let passTDs = stats["passing_TD"] ?? 0
            let ints = stats["passing_INT"] ?? 0
            totalPts += passYards * 0.04
            totalPts += passTDs * 4.0
            totalPts -= ints * 1.0

            // Rushing
            let rushYards = stats["rushing_YDS"] ?? 0
            let rushTDs = stats["rushing_TD"] ?? 0
            totalPts += rushYards * 0.1
            totalPts += rushTDs * 6.0

            // Receiving
            let receptions = stats["receiving_REC"] ?? 0
            let recYards = stats["receiving_YDS"] ?? 0
            let recTDs = stats["receiving_TD"] ?? 0
            totalPts += receptions * 1.0  // PPR
            totalPts += recYards * 0.1
            totalPts += recTDs * 6.0

            // Fumbles
            let splitLosses = ["pass", "rush", "rec", "kick", "punt"].reduce(0.0) { $0 + (stats["fumbles_\($1)Lost"] ?? 0) }
            let fumblesLost = stats["fumbles_LOST"] ?? stats["fumbles_FUM"] ?? splitLosses
            totalPts -= fumblesLost * 1.0

            let fppg = totalPts / Double(gp)
            results[athleteID] = (fppg: fppg, gamesPlayed: gp)
        }

        return results
    }

    // MARK: - Salary Estimation

    /// Estimate NFL DFS salary based on position and FPPG rating.
    /// Uses position-tiered salary ranges with stable hash jitter.
    private func estimateNFLSalary(position: String, fppg: Double, athleteID: String) -> Int {
        let (minSal, maxSal, maxFPPG): (Int, Int, Double)
        switch position {
        case "QB":  (minSal, maxSal, maxFPPG) = (5500, 9500, 25.0)
        case "RB":  (minSal, maxSal, maxFPPG) = (4000, 8500, 20.0)
        case "WR":  (minSal, maxSal, maxFPPG) = (3500, 8000, 18.0)
        case "TE":  (minSal, maxSal, maxFPPG) = (3000, 6500, 14.0)
        case "K":   (minSal, maxSal, maxFPPG) = (3500, 5000, 10.0)
        case "DST": (minSal, maxSal, maxFPPG) = (3000, 5500, 12.0)
        default:    (minSal, maxSal, maxFPPG) = (3500, 7000, 15.0)
        }

        let fraction = min(1.0, max(0, fppg / maxFPPG))
        let curved = pow(fraction, 0.7)
        let baseSalary = minSal + Int(curved * Double(maxSal - minSal))

        // Stable per-player jitter (+/-$100) from athlete ID hash
        let stableHash = athleteID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let jitter = (abs(stableHash) % 200) - 100

        let salary = max(minSal, min(maxSal, baseSalary + jitter))
        return (salary / 100) * 100  // round to nearest $100
    }

    // MARK: - Projection

    /// Project fantasy points based on position, FPPG, and salary.
    private func projectNFLPoints(position: String, fppg: Double, salary: Int, athleteID: String) -> Double {
        // Blend FPPG with salary-implied projection
        let salaryFraction = Double(salary - 3000) / Double(10000 - 3000)
        let salaryProj: Double
        switch position {
        case "QB":  salaryProj = 10.0 + salaryFraction * 18.0   // 10-28 pts
        case "RB":  salaryProj = 6.0 + salaryFraction * 16.0    // 6-22 pts
        case "WR":  salaryProj = 5.0 + salaryFraction * 15.0    // 5-20 pts
        case "TE":  salaryProj = 4.0 + salaryFraction * 12.0    // 4-16 pts
        case "K":   salaryProj = 5.0 + salaryFraction * 7.0     // 5-12 pts
        case "DST": salaryProj = 4.0 + salaryFraction * 8.0     // 4-12 pts
        default:    salaryProj = 5.0 + salaryFraction * 12.0
        }

        // Blend: weight FPPG heavily if available, else rely on salary projection
        let blended: Double
        if fppg > 0.5 {
            blended = fppg * 0.7 + salaryProj * 0.3
        } else {
            blended = salaryProj
        }

        // Stable per-player jitter (+/-5%)
        let stableHash = athleteID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let jitterFraction = (Double(abs(stableHash) % 100) - 50.0) / 1000.0
        let adjusted = blended * (1.0 + jitterFraction)
        return max(2.0, (adjusted * 10).rounded() / 10)
    }

    // MARK: - Roster Parsing Helpers

    /// Parse NFL roster from raw JSON when Codable decoding fails.
    private func parseNFLRosterJSON(_ json: [String: Any]) -> [(id: String, name: String, position: String, injuryStatus: String?)] {
        var athletes: [(id: String, name: String, position: String, injuryStatus: String?)] = []

        // Try grouped format: { "athletes": [ { "position": "Quarterbacks", "items": [...] }, ... ] }
        if let athleteGroups = json["athletes"] as? [[String: Any]] {
            for group in athleteGroups {
                let groupPosition = group["position"] as? String
                let items = group["items"] as? [[String: Any]] ?? []
                for item in items {
                    guard let id = item["id"] as? String ?? (item["id"] as? Int).map({ String($0) }) else { continue }
                    let name = item["displayName"] as? String ?? item["fullName"] as? String ?? "Player"
                    var pos = "UTIL"
                    if let posDict = item["position"] as? [String: Any] {
                        pos = posDict["abbreviation"] as? String ?? posDict["displayName"] as? String ?? "UTIL"
                    } else if let gp = groupPosition {
                        pos = mapNFLGroupPosition(gp)
                    }
                    let mappedPos = mapNFLPosition(pos)
                    guard isRelevantNFLPosition(mappedPos) else { continue }

                    var injury: String? = nil
                    if let injuries = item["injuries"] as? [[String: Any]], let first = injuries.first {
                        injury = mapNFLInjuryStatus(first["status"] as? String, athleteStatus: nil)
                    }

                    athletes.append((id: id, name: name, position: mappedPos, injuryStatus: injury))
                }
            }
        }

        return athletes
    }

    /// Map ESPN position group name to abbreviation
    private func mapNFLGroupPosition(_ groupPosition: String?) -> String {
        guard let gp = groupPosition?.lowercased() else { return "UTIL" }
        if gp.contains("quarterback") { return "QB" }
        if gp.contains("running back") { return "RB" }
        if gp.contains("wide receiver") { return "WR" }
        if gp.contains("tight end") { return "TE" }
        if gp.contains("kicker") || gp.contains("place") { return "K" }
        if gp.contains("defensive") || gp.contains("linebacker") || gp.contains("safety") || gp.contains("corner") {
            return "LB"
        }
        if gp.contains("offensive") { return "OL" }
        return "UTIL"
    }

    /// Map raw position abbreviation to DFS-relevant position
    private func mapNFLPosition(_ raw: String) -> String {
        let upper = raw.uppercased().trimmingCharacters(in: .whitespaces)
        switch upper {
        case "QB": return "QB"
        case "RB", "HB", "FB": return "RB"
        case "WR": return "WR"
        case "TE": return "TE"
        case "K", "PK": return "K"
        case "DEF", "DST": return "DST"
        default: return upper
        }
    }

    /// Check if position is relevant for NFL DFS player pool. No K — DK
    /// Classic has no kicker slot, so kickers would be undraftable dead
    /// weight in a positional-slot lineup.
    private func isRelevantNFLPosition(_ position: String) -> Bool {
        // K: DK prices kickers in every showdown (never in classic — the
        // classic pricing pass drops them from the main pool on its own).
        return ["QB", "RB", "WR", "TE", "K"].contains(position)
    }

    /// Map NFL injury status strings to abbreviated codes
    private func mapNFLInjuryStatus(_ injuryStatus: String?, athleteStatus: String?) -> String? {
        if let status = athleteStatus?.lowercased() {
            if status.contains("injured-reserve") || status.contains("injured reserve") { return "IR" }
        }
        guard let status = injuryStatus?.lowercased() else { return nil }
        if status.contains("out") { return "O" }
        if status.contains("questionable") { return "Q" }
        if status.contains("doubtful") { return "D" }
        if status.contains("probable") { return "P" }
        if status.contains("injured reserve") || status.contains("injured-reserve") { return "IR" }
        return nil
    }

    /// Estimate team defense FPPG from available individual defensive player ratings.
    private func estimateTeamDefenseFPPG(ratings: [String: (fppg: Double, gamesPlayed: Int)]) -> Double {
        // Default team defense FPPG (league average is roughly 7-8 DK pts)
        return 7.5
    }

    // MARK: - Helpers

    private func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

// MARK: - NFL Live Scoring Provider

nonisolated struct ESPNNFLDFSLiveScoringProvider: DFSLiveScoringProvider, Sendable {
    private let session: URLSession

    private static let nflDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let value = try container.singleValueContainer().decode(String.self)
            let formatters: [DateFormatter] = [
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"; return f }(),
                { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"; return f }(),
            ]
            for formatter in formatters {
                if let date = formatter.date(from: value) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported NFL date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// DraftKings NFL Fantasy Scoring:
    /// - Pass Yard: +0.04 pts (25 yards per point)
    /// - Pass TD: +4.0 pts
    /// - Interception thrown: -1.0 pt
    /// - Rush Yard: +0.1 pts (10 yards per point)
    /// - Rush TD: +6.0 pts
    /// - Reception: +1.0 pt (PPR)
    /// - Receiving Yard: +0.1 pts
    /// - Receiving TD: +6.0 pts
    /// - Fumble Lost: -1.0 pt
    /// - 2PT Conversion: +2.0 pts
    /// - FG Made: +3.0 pts (0–39 yards), +4.0 (40–49), +5.0 (50+)
    /// - PAT Made: +1.0 pt
    /// - Sack (DEF): +1.0 pt
    /// - INT (DEF): +2.0 pts
    /// - Fumble Recovery (DEF): +2.0 pts
    /// - Defensive TD: +6.0 pts
    /// - Safety (DEF): +2.0 pts
    /// - Points Allowed 0: +10.0, 1-6: +7.0, 7-13: +4.0, 14-20: +1.0, 21-27: 0, 28-34: -1.0, 35+: -4.0
    @concurrent func fetchScoreSnapshot(for games: [DFSSlateGame]) async throws -> DFSScoreSnapshot {
        var pointsByPlayerID: [String: Double] = [:]
        var statsByPlayerID: [String: DFSPlayerLiveStats] = [:]
        var gameLiveInfo: [String: DFSGameLiveInfo] = [:]
        var allGamesFinal = true

        guard !games.isEmpty else {
            return DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: false)
        }

        // Fetch game summaries in parallel
        let gameResults: [(gameID: String, info: DFSGameLiveInfo, playerStats: [(String, Double, DFSPlayerLiveStats)], isFinal: Bool)] =
            await withTaskGroup(of: (String, DFSGameLiveInfo, [(String, Double, DFSPlayerLiveStats)], Bool)?.self) { group in
                for game in games {
                    group.addTask {
                        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=\(game.id)") else {
                            return nil
                        }

                        guard let (data, response) = try? await self.session.data(from: url),
                              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            print("[NFL-Score] Failed to fetch summary for event \(game.id)")
                            return nil
                        }

                        let info = self.extractGameLiveInfo(payload: payload, game: game)
                        let isFinal = footballFinalBoxScoreIsComplete(payload)

                        var playerResults: [(String, Double, DFSPlayerLiveStats)] = []
                        if info.state != "pre" {
                            playerResults = self.extractNFLPlayerStats(
                                payload: payload,
                                game: game,
                                gameInfo: info
                            )
                        }

                        return (game.id, info, playerResults, isFinal)
                    }
                }

                var results: [(String, DFSGameLiveInfo, [(String, Double, DFSPlayerLiveStats)], Bool)] = []
                for await result in group {
                    if let result { results.append(result) }
                }
                return results.map { (gameID: $0.0, info: $0.1, playerStats: $0.2, isFinal: $0.3) }
            }

        for result in gameResults {
            gameLiveInfo[result.gameID] = result.info
            if !result.isFinal { allGamesFinal = false }
            for (playerID, fantasy, stats) in result.playerStats {
                pointsByPlayerID[playerID] = fantasy
                var tagged = stats
                tagged.gameID = result.gameID
                statsByPlayerID[playerID] = tagged
            }
        }

        if gameResults.count != games.count { allGamesFinal = false }

        print("[NFL-Score] Total: \(gameResults.count)/\(games.count) games fetched, \(pointsByPlayerID.count) player scores")

        return DFSScoreSnapshot(
            playerFantasyPoints: pointsByPlayerID,
            playerLiveStats: statsByPlayerID,
            gameLiveInfo: gameLiveInfo,
            allGamesFinal: allGamesFinal
        )
    }

    // MARK: - Extract Game Live Info

    nonisolated private func extractGameLiveInfo(payload: [String: Any], game: DFSSlateGame) -> DFSGameLiveInfo {
        var awayTeam = game.awayTeam, homeTeam = game.homeTeam
        var awayScore = 0, homeScore = 0
        var clock = "", period = 0, state = "pre"

        if let header = payload["header"] as? [String: Any],
           let competitions = header["competitions"] as? [[String: Any]],
           let competition = competitions.first {

            if let status = competition["status"] as? [String: Any],
               let typeInfo = status["type"] as? [String: Any],
               let stateStr = typeInfo["state"] as? String {
                state = stateStr
            }

            if let status = competition["status"] as? [String: Any] {
                clock = status["displayClock"] as? String ?? ""
                period = status["period"] as? Int ?? 0
            }

            if let competitors = competition["competitors"] as? [[String: Any]] {
                for competitor in competitors {
                    let score = Int(competitor["score"] as? String ?? "0") ?? 0
                    let homeAway = competitor["homeAway"] as? String ?? ""
                    let team = (competitor["team"] as? [String: Any])?["abbreviation"] as? String ?? ""
                    if homeAway == "home" {
                        homeScore = score
                        if homeTeam.isEmpty { homeTeam = team }
                    } else {
                        awayScore = score
                        if awayTeam.isEmpty { awayTeam = team }
                    }
                }
            }
        }

        return DFSGameLiveInfo(
            id: game.id,
            awayTeam: awayTeam,
            homeTeam: homeTeam,
            awayScore: awayScore,
            homeScore: homeScore,
            // displayStatus adds the quarter/OT label once for every view.
            clock: clock,
            period: period,
            state: state,
            sportType: "nfl"
        )
    }

    /// ESPN's box score supplies FG makes/attempts, while scoring plays supply
    /// each made kick's distance. Never infer all distances from the longest FG.
    nonisolated private func kickingDistanceBonus(payload: [String: Any], name: String, team: String, made: Int) -> Double {
        guard !team.isEmpty, let plays = payload["scoringPlays"] as? [[String: Any]],
              let pattern = try? NSRegularExpression(pattern: "^\\s*" + NSRegularExpression.escapedPattern(for: name)
                + "\\s+(\\d{1,2})\\s+(?:yd|yard)\\s+field\\s+goal\\b", options: .caseInsensitive) else { return 0 }
        var distances: [String: Int] = [:]
        for play in plays {
            let type = play["type"] as? [String: Any] ?? [:]
            guard (type["id"] as? String == "59" || (type["text"] as? String)?.lowercased() == "field goal good"),
                  (play["team"] as? [String: Any])?["abbreviation"] as? String == team,
                  let id = play["id"] as? String, !id.isEmpty, let text = play["text"] as? String,
                  let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text), let yards = Int(text[range]), yards > 0 else { continue }
            distances[id] = yards
        }
        // Score corrections and partial feeds can temporarily disagree. Count
        // the official makes once; add bonuses only from a coherent kick list.
        guard distances.count == made else { return 0 }
        return distances.values.reduce(0) { $0 + ($1 >= 50 ? 2 : $1 >= 40 ? 1 : 0) }
    }

    // MARK: - Extract NFL Player Stats from Boxscore

    private func statColumn(in group: [String: Any], key: String, labels: Set<String>) -> Int? {
        let keys = group["keys"] as? [String] ?? []
        let headings = group["labels"] as? [String] ?? []
        return keys.firstIndex(of: key) ?? headings.firstIndex { labels.contains($0.uppercased()) }
    }

    private func boxCount(in group: [String: Any]?, key: String, labels: Set<String>, totalsOnly: Bool = false) -> Int? {
        guard let group, let column = statColumn(in: group, key: key, labels: labels) else { return nil }
        func count(_ row: [String]?) -> Int? {
            guard let row, row.indices.contains(column), let value = Int(row[column]), value >= 0 else { return nil }
            return value
        }
        if let total = count(group["totals"] as? [String]) { return total }
        guard !totalsOnly, let players = group["athletes"] as? [[String: Any]], !players.isEmpty else { return nil }
        let counts = players.compactMap { count($0["stats"] as? [String]) }
        return counts.count == players.count ? counts.reduce(0, +) : nil
    }

    private func interceptionCount(in group: [String: Any]) -> Int? {
        boxCount(in: group, key: "interceptions", labels: ["INT"])
    }

    private func teamFumblesLost(_ team: String, in boxscore: [String: Any]) -> Int? {
        guard let teams = boxscore["teams"] as? [[String: Any]],
              let block = teams.first(where: { ($0["team"] as? [String: Any])?["abbreviation"] as? String == team }),
              let stats = block["statistics"] as? [[String: Any]],
              let lost = stats.first(where: { $0["name"] as? String == "fumblesLost" }) else { return nil }
        let raw = lost["displayValue"] as? String ?? (lost["value"] as? NSNumber)?.stringValue
        guard let raw, let count = Int(raw), count >= 0 else { return nil }
        return count
    }

    nonisolated private func extractNFLPlayerStats(
        payload: [String: Any],
        game: DFSSlateGame,
        gameInfo: DFSGameLiveInfo
    ) -> [(String, Double, DFSPlayerLiveStats)] {
        guard let boxscore = payload["boxscore"] as? [String: Any],
              let playersArr = boxscore["players"] as? [[String: Any]] else {
            print("[NFL-Score] No boxscore.players in payload for event \(game.id)")
            return []
        }

        var results: [(String, Double, DFSPlayerLiveStats)] = []

        let gameStatus = gameInfo.displayStatus
        let gameFinal = gameInfo.state == "post"

        // Track team abbreviations for DEF scoring
        let teamAbbrevs = [gameInfo.awayTeam, gameInfo.homeTeam]
        let statsByTeam = Dictionary(playersArr.compactMap { block -> (String, [[String: Any]])? in
            guard let team = (block["team"] as? [String: Any])?["abbreviation"] as? String,
                  let statistics = block["statistics"] as? [[String: Any]] else { return nil }
            return (team, statistics)
        }, uniquingKeysWith: { first, _ in first })

        let conversions = DFSFootballConversions.counts(in: payload)

        // Accumulate stats by player across all stat categories
        var playerStatAccum: [String: (name: String, passYards: Double, passTDs: Double, ints: Double,
                                        carries: Double, rushYards: Double, rushTDs: Double,
                                        receptions: Double, recYards: Double, recTDs: Double,
                                        fumblesLost: Double, twoPointConv: Int,
                                        fgMade: Double, fgAtt: Double, patMade: Double, patAtt: Double,
                                        completions: Double, passAttempts: Double,
                                        targets: Double,
                                        sacks: Double, defInts: Double, fumRec: Double, defTDs: Double, safeties: Double,
                                        returnTDs: Double)] = [:]

        var teamByPlayerID: [String: String] = [:]
        for teamBlock in playersArr {
            guard let statistics = teamBlock["statistics"] as? [[String: Any]] else { continue }
            let blockTeam = (teamBlock["team"] as? [String: Any])?["abbreviation"] as? String ?? ""

            for statCategory in statistics {
                let categoryName = (statCategory["name"] as? String ?? "").lowercased()
                guard let athletes = statCategory["athletes"] as? [[String: Any]] else { continue }
                let labels = statCategory["labels"] as? [String] ?? []
                let lostColumn = categoryName == "fumbles" ? statColumn(in: statCategory, key: "fumblesLost", labels: ["LOST"]) : nil

                for athleteEntry in athletes {
                    guard let athleteDict = athleteEntry["athlete"] as? [String: Any],
                          let athleteID = athleteDict["id"] as? String,
                          let athleteName = athleteDict["displayName"] as? String ?? athleteDict["shortName"] as? String else { continue }
                    guard let statsArr = athleteEntry["stats"] as? [String] else { continue }

                    let playerID = "nfl-\(athleteID)"
                    if !blockTeam.isEmpty { teamByPlayerID[playerID] = blockTeam }
                    if playerStatAccum[playerID] == nil {
                        playerStatAccum[playerID] = (name: athleteName,
                            passYards: 0, passTDs: 0, ints: 0,
                            carries: 0, rushYards: 0, rushTDs: 0,
                            receptions: 0, recYards: 0, recTDs: 0,
                            fumblesLost: 0, twoPointConv: conversions[athleteID] ?? 0,
                            fgMade: 0, fgAtt: 0, patMade: 0, patAtt: 0,
                            completions: 0, passAttempts: 0,
                            targets: 0,
                            sacks: 0, defInts: 0, fumRec: 0, defTDs: 0, safeties: 0,
                            returnTDs: 0)
                    }

                    // FUM includes retained fumbles and every LOST. Penalize only LOST, once.
                    if categoryName == "fumbles" {
                        if let lostColumn, statsArr.indices.contains(lostColumn),
                           let lost = Int(statsArr[lostColumn]), lost >= 0 {
                            playerStatAccum[playerID]?.fumblesLost = Double(lost)
                        }
                        continue
                    }

                    for (i, label) in labels.enumerated() where i < statsArr.count {
                        let rawValue = statsArr[i]
                        let upperLabel = label.uppercased()

                        let key = (statCategory["keys"] as? [String]).flatMap { i < $0.count ? $0[i].lowercased() : nil } ?? ""
                        let isFieldGoal = categoryName == "kicking"
                            && (["FG", "FGM/A", "FGM/ATT", "C/ATT"].contains(upperLabel)
                                || key == "fieldgoalsmade/fieldgoalattempts" || key == "fieldgoalsmade-fieldgoalattempts")
                        if upperLabel == "C/ATT" || isFieldGoal {
                            let parts = rawValue.split(whereSeparator: { $0 == "/" || $0 == "-" })
                            if parts.count == 2 {
                                if categoryName == "passing" {
                                    playerStatAccum[playerID]?.completions += Double(parts[0]) ?? 0
                                    playerStatAccum[playerID]?.passAttempts += Double(parts[1]) ?? 0
                                } else if categoryName == "kicking" {
                                    playerStatAccum[playerID]?.fgMade += Double(parts[0]) ?? 0
                                    playerStatAccum[playerID]?.fgAtt += Double(parts[1]) ?? 0
                                }
                            }
                        } else if categoryName == "passing" {
                            let val = Double(rawValue) ?? 0
                            switch upperLabel {
                            case "YDS": playerStatAccum[playerID]?.passYards += val
                            case "TD": playerStatAccum[playerID]?.passTDs += val
                            case "INT": playerStatAccum[playerID]?.ints += val
                            default: break
                            }
                        } else if categoryName == "rushing" {
                            let val = Double(rawValue) ?? 0
                            switch upperLabel {
                            case "CAR": playerStatAccum[playerID]?.carries += val
                            case "YDS": playerStatAccum[playerID]?.rushYards += val
                            case "TD": playerStatAccum[playerID]?.rushTDs += val
                            default: break
                            }
                        } else if categoryName == "receiving" {
                            let val = Double(rawValue) ?? 0
                            switch upperLabel {
                            case "REC": playerStatAccum[playerID]?.receptions += val
                            case "YDS": playerStatAccum[playerID]?.recYards += val
                            case "TD": playerStatAccum[playerID]?.recTDs += val
                            case "TAR", "TGTS": playerStatAccum[playerID]?.targets += val
                            default: break
                            }
                        } else if categoryName == "kicking" {
                            if upperLabel == "XP" || key == "extrapointsmade/extrapointattempts" || key == "extrapointsmade-extrapointattempts" {
                                let parts = rawValue.split(whereSeparator: { $0 == "/" || $0 == "-" })
                                if parts.count == 2 {
                                    playerStatAccum[playerID]?.patMade += Double(parts[0]) ?? 0
                                    playerStatAccum[playerID]?.patAtt += Double(parts[1]) ?? 0
                                }
                            }
                        } else if categoryName == "defensive" {
                            let val = Double(rawValue) ?? 0
                            switch upperLabel {
                            case "SACKS", "SCK": playerStatAccum[playerID]?.sacks += val
                            case "INT": playerStatAccum[playerID]?.defInts += val
                            case "FR", "FUMREC": playerStatAccum[playerID]?.fumRec += val
                            case "TD": playerStatAccum[playerID]?.defTDs += val
                            case "SFTY", "SAF": playerStatAccum[playerID]?.safeties += val
                            default: break
                            }
                        } else if categoryName == "kickreturns" || categoryName == "puntreturns" {
                            // DK: kick / punt return TD = 6 for the returner.
                            if upperLabel == "TD" { playerStatAccum[playerID]?.returnTDs += Double(rawValue) ?? 0 }
                        }
                    }
                }
            }
        }

        // Calculate fantasy points for each player
        for (playerID, stats) in playerStatAccum {
            var pts = 0.0

            // Passing
            pts += stats.passYards * 0.04
            pts += stats.passTDs * 4.0
            pts -= stats.ints * 1.0

            // Rushing
            pts += stats.rushYards * 0.1
            pts += stats.rushTDs * 6.0

            // Receiving (PPR)
            pts += stats.receptions * 1.0
            pts += stats.recYards * 0.1
            pts += stats.recTDs * 6.0

            // Fumbles
            pts -= stats.fumblesLost * 1.0
            pts += Double(stats.twoPointConv) * 2.0

            // Kicking
            pts += stats.fgMade * 3.0
            pts += stats.patMade * 1.0
            if stats.fgMade > 0 {
                pts += kickingDistanceBonus(payload: payload, name: stats.name, team: teamByPlayerID[playerID] ?? "", made: Int(stats.fgMade))
            }

            // Kick / punt return TDs
            pts += stats.returnTDs * 6.0

            // DK yardage bonuses: 300+ pass, 100+ rush, 100+ rec = +3 each
            if stats.passYards >= 300 { pts += 3.0 }
            if stats.rushYards >= 100 { pts += 3.0 }
            if stats.recYards >= 100 { pts += 3.0 }

            let roundedPts = (pts * 10).rounded() / 10

            var liveStats = DFSPlayerLiveStats(
                extraStats: {
                    // INT/FUML split so the UI can show "1 INT" instead of
                    // the ambiguous combined "1 TO" (turnovers field keeps
                    // the sum for scoring/back-compat).
                    var ex: [String: Int] = [:]
                    if stats.twoPointConv > 0 { ex["2PT"] = stats.twoPointConv }
                    if stats.ints > 0 { ex["INT"] = Int(stats.ints) }
                    if stats.fumblesLost > 0 { ex["FUML"] = Int(stats.fumblesLost) }
                    // Carries: volume is the read raw yardage hides.
                    if stats.carries > 0 { ex["CAR"] = Int(stats.carries) }
                    if stats.returnTDs > 0 { ex["RETTD"] = Int(stats.returnTDs) }
                    if stats.fgMade > 0 || stats.fgAtt > 0 { ex["FGM"] = Int(stats.fgMade); ex["FGA"] = Int(stats.fgAtt) }
                    if stats.patMade > 0 || stats.patAtt > 0 { ex["XPM"] = Int(stats.patMade); ex["XPA"] = Int(stats.patAtt) }
                    return ex.isEmpty ? nil : ex
                }(),
                name: stats.name,
                points: Int(stats.passYards),           // passYards (scaled int)
                rebounds: Int(stats.rushYards),          // rushYards
                assists: Int(stats.receptions),         // receptions
                steals: Int(stats.passTDs),             // passTDs
                blocks: Int(stats.rushTDs),             // rushTDs
                turnovers: Int(stats.ints + stats.fumblesLost), // INTs + fumbles lost
                minutes: gameStatus,                    // game status string
                fgm: Int(stats.completions),            // pass completions
                fga: Int(stats.passAttempts),            // pass attempts
                threePM: Int(stats.recTDs),             // receiving TDs
                threePA: Int(stats.targets),            // targets
                ftm: Int(stats.fgMade),                 // field goals made
                fta: Int(stats.recYards),               // REC YARDS; kicker attempts live in extraStats["FGA"]
                fantasyPoints: roundedPts,
                gameStatus: gameStatus,
                gameFinal: gameFinal
            )

            liveStats.team = teamByPlayerID[playerID]
            results.append((playerID, roundedPts, liveStats))
        }

        // Build DEF scoring for each team
        for teamAbbrev in teamAbbrevs {
            let defPlayerID = "nfl-def-\(teamAbbrev)"
            let home = teamAbbrev == gameInfo.homeTeam
            let opponent = home ? gameInfo.awayTeam : gameInfo.homeTeam
            let opposingScore = home ? gameInfo.awayScore : gameInfo.homeScore

            // Aggregate defensive stats from boxscore for this team
            var teamSacks = 0.0, teamDefTDs = 0.0, teamSafeties = 0.0
            let teamStats = statsByTeam[teamAbbrev] ?? []
            let opponentStats = statsByTeam[opponent] ?? []
            func category(_ names: Set<String>, in statistics: [[String: Any]]) -> [String: Any]? {
                statistics.first { names.contains(($0["name"] as? String ?? "").lowercased()) }
            }
            let defensive = category(["defensive"], in: teamStats)
            // ESPN lists picks in a separate interceptions block. The opposing
            // passing box is a fallback when that block is missing live.
            let teamDefInts = category(["interceptions", "defensiveinterceptions"], in: teamStats).flatMap(interceptionCount(in:))
                ?? category(["passing"], in: opponentStats).flatMap(interceptionCount(in:))
                ?? defensive.flatMap(interceptionCount(in:)) ?? 0

            // Each opponent loss is one D/ST takeaway, including special teams.
            // Prefer the team count (even zero). Individual REC rows can include
            // recoveries of a team's own fumbles, so only use the REC total.
            let teamFumRec = teamFumblesLost(opponent, in: boxscore)
                ?? boxCount(in: category(["fumbles"], in: opponentStats), key: "fumblesLost", labels: ["LOST"])
                ?? boxCount(in: defensive, key: "fumblesRecovered", labels: ["FR", "FUMREC"])
                ?? boxCount(in: category(["fumbles"], in: teamStats), key: "fumblesRecovered", labels: ["REC"], totalsOnly: true)
                ?? 0

            if let labels = defensive?["labels"] as? [String], let athletes = defensive?["athletes"] as? [[String: Any]] {
                for athlete in athletes {
                    guard let stats = athlete["stats"] as? [String] else { continue }
                    for (label, rawValue) in zip(labels, stats) {
                        let value = Double(rawValue) ?? 0
                        switch label.uppercased() {
                        case "SACKS", "SCK": teamSacks += value
                        case "TD": teamDefTDs += value
                        case "SFTY", "SAF": teamSafeties += value
                        default: break
                        }
                    }
                }
            }

            var defPts = 0.0
            defPts += teamSacks * 1.0
            defPts += Double(teamDefInts) * 2.0
            defPts += Double(teamFumRec) * 2.0
            defPts += teamDefTDs * 6.0
            defPts += teamSafeties * 2.0

            // Points allowed scoring
            if gameInfo.state == "in" || gameInfo.state == "post" {
                if opposingScore == 0 {
                    defPts += 10.0
                } else if opposingScore <= 6 {
                    defPts += 7.0
                } else if opposingScore <= 13 {
                    defPts += 4.0
                } else if opposingScore <= 20 {
                    defPts += 1.0
                } else if opposingScore <= 27 {
                    defPts += 0.0
                } else if opposingScore <= 34 {
                    defPts -= 1.0
                } else {
                    defPts -= 4.0
                }
            }

            let roundedDefPts = (defPts * 10).rounded() / 10

            var defStats = DFSPlayerLiveStats(
                name: "\(teamAbbrev) Defense",
                points: 0,
                rebounds: 0,
                assists: 0,
                steals: Int(teamSacks),
                blocks: teamDefInts,
                turnovers: teamFumRec,
                minutes: gameStatus,
                fgm: Int(teamDefTDs),
                fga: Int(teamSafeties),
                threePM: 0,
                threePA: 0,
                ftm: 0,
                fta: opposingScore,
                fantasyPoints: roundedDefPts,
                gameStatus: gameStatus,
                gameFinal: gameFinal
            )

            defStats.team = teamAbbrev
            results.append((defPlayerID, roundedDefPts, defStats))
        }

        return results
    }

    private static func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

// MARK: - NFL ESPN Codable Models

struct NFLScoreboardResponse: Codable, Sendable {
    let events: [NFLScoreboardEvent]
}

struct NFLScoreboardEvent: Codable, Sendable {
    let id: String
    let name: String?
    let date: Date
    let competitions: [NFLScoreboardCompetition]
}

struct NFLScoreboardCompetition: Codable, Sendable {
    let id: String
    let date: Date
    let competitors: [NFLScoreboardCompetitor]
    let status: NFLCompetitionStatus
}

struct NFLScoreboardCompetitor: Codable, Sendable {
    let id: String
    let homeAway: String?
    let team: NFLTeamRef
    let score: String?
    let records: [NFLRecord]?
}

struct NFLTeamRef: Codable, Sendable {
    let id: String
    let abbreviation: String
    let displayName: String?
    let shortDisplayName: String?
}

struct NFLRecord: Codable, Sendable {
    let summary: String?
    let type: String?
}

struct NFLCompetitionStatus: Codable, Sendable {
    let clock: Double?
    let displayClock: String?
    let period: Int?
    let type: NFLStatusType
}

struct NFLStatusType: Codable, Sendable {
    let id: String?
    let name: String?
    let state: String  // "pre", "in", "post"
    let completed: Bool?
}

struct NFLRosterResponse: Codable, Sendable {
    let athletes: [NFLRosterAthleteGroup]?
}

struct NFLRosterAthleteGroup: Codable, Sendable {
    let position: String?
    let items: [NFLRosterAthlete]?
}

struct NFLRosterAthlete: Codable, Sendable {
    let id: String
    let fullName: String?
    let displayName: String?
    let shortName: String?
    let position: NFLRosterPosition?
    let injuries: [NFLRosterInjury]?
    let status: NFLAthleteStatus?
}

struct NFLRosterPosition: Codable, Sendable {
    let abbreviation: String?
}

struct NFLRosterInjury: Codable, Sendable {
    let status: String?
}

struct NFLAthleteStatus: Codable, Sendable {
    let type: String?  // "active", "injured-reserve", etc.
}
