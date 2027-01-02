import Foundation

nonisolated enum CFBRosterSlots {
    static let classic = ["QB", "RB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX"]

    static func fits(_ position: String, slot: String) -> Bool {
        switch slot {
        case "FLEX": return ["RB", "WR", "TE"].contains(position)
        case "SFLEX": return ["QB", "RB", "WR", "TE"].contains(position)
        default: return position == slot
        }
    }

    /// Keep all eight roster slots, including vacancies. Additional picks in
    /// malformed locked fields still score but don't occupy a roster slot.
    struct Layout {
        let slots: [(slot: String, index: Int?)]
        let additional: [(index: Int, slot: String)]

        /// Callers working with players only (e.g. the user's lineup) need
        /// the original indices, never a placeholder in place of a player.
        var picks: [(index: Int, slot: String)] {
            slots.compactMap { row in row.index.map { ($0, row.slot) } } + additional
        }
    }

    static func isDraftOrder(_ positions: [String]) -> Bool {
        positions.count == classic.count && classic.indices.allSatisfy { fits(positions[$0], slot: classic[$0]) }
    }

    /// Saved picks can arrive in salary order. Check the underlying positions,
    /// never the display badges (which can include placeholders).
    static func canFillClassic(_ ids: [String], positions: [String: String]) -> Bool {
        guard ids.count == classic.count, Set(ids).count == classic.count else { return false }
        let roles = ids.map { positions[$0] ?? "" }
        guard !roles.contains(""), !roles.contains("UTIL") else { return false }
        return isDraftOrder(roles) || layout(roles).additional.isEmpty
    }

    static func layout(_ positions: [String]) -> Layout {
        func unknown(_ i: Int) -> Bool { positions[i].isEmpty || positions[i] == "UTIL" }
        if positions.count == classic.count && classic.indices.allSatisfy({ i in
            unknown(i) || fits(positions[i], slot: classic[i])
        }) {
            return Layout(slots: classic.indices.map { (classic[$0], $0) }, additional: [])
        }

        // QB and SFLEX sit at opposite ends of the draft. If a legacy
        // lineup has more than two QBs, keep the one nearest each end.
        // Never move a player when a reserved pick becomes visible.
        let indices = positions.indices
        var quarterbacks = indices.filter { positions[$0] == "QB" }
        if quarterbacks.count > 2 {
            quarterbacks.removeSubrange(1..<(quarterbacks.count - 1))
        }
        let order = quarterbacks + indices.filter { positions[$0] != "QB" }
        let owners = DFSSlotMatcher.match(playerCount: order.count, slots: classic) {
            fits(positions[order[$0]], slot: $1)
        }
        var unresolved = indices.filter(unknown).makeIterator()
        let slots = classic.indices.map { slot in
            (slot: classic[slot], index: owners[slot].map { order[$0] } ?? unresolved.next())
        }
        let assigned = Set(slots.compactMap(\.index))
        let additional = indices.filter { !assigned.contains($0) }.map { ($0, positions[$0]) }
        return Layout(slots: slots, additional: additional)
    }
}

// MARK: - NCAAFB DFS Slate Provider

/// Simple in-memory cache for NCAAFB slates (mirrors UFCSlateCache pattern)
private final class NCAAFBSlateCache {
    static let shared = NCAAFBSlateCache()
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

nonisolated struct ESPNNCAAFBDFSSlateProvider: DFSSlateProvider {
    private let session: URLSession

    private static let cfbDecoder: JSONDecoder = {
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
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported CFB date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    @concurrent func fetchSlate() async throws -> DFSSlate {
        if !DFSSlateDateScope.isExplicit, let cached = NCAAFBSlateCache.shared.get() {
            return cached
        }

        // Start fetching real DraftKings salaries in parallel with ESPN data.
        // `rgSalaries` is the day's AGGREGATE (every DK slate merged) — good
        // for "does DK price this player at all", useless for slate scope.
        // `dkClassicSlates` is DK's actual classic-slate structure and is what
        // defines Main + window slates below.
        async let rgSalaries = RotoGrindersSalaryProvider.shared.fetchSalaries(sport: "cfb", maxClassicSalary: 10000)
        async let dkClassicSlatesTask = RotoGrindersSalaryProvider.shared.fetchClassicSlates(sport: "cfb")
        // Union of every SHOWDOWN slate's prices. Needed for the depth trim:
        // RG's aggregate players.json 404s for CFB, so `rgSalaries` resolves
        // to the classic slates only — a showdown-only game's players (Jordan
        // Shipp, Jeremy Payne) would look unpriced and get capped out of the
        // pool by the depth trim even though DK prices them.
        async let dkShowdownSalariesTask = RotoGrindersSalaryProvider.shared.fetchAllShowdownSalaries(sport: "cfb")

        // 1. Fetch NCAAFB scoreboard events
        var events = try await fetchNCAAFBEvents()
        var publishedBoards: [DFSUpcomingSlate] = []
        if DFSSlateDateScope.isExplicit {
            // Saturday's ESPN schedule also contains dozens of unpriced games.
            // Load roster/projection data only for complete published boards;
            // otherwise those extra squads make the real salary feed look stale.
            let schedule = events.compactMap { event -> DFSSlateGame? in
                guard let competition = event.competitions.first,
                      let away = competition.competitors.first(where: { $0.homeAway == "away" }),
                      let home = competition.competitors.first(where: { $0.homeAway == "home" }) else { return nil }
                return .init(id: event.id, awayTeam: away.team.abbreviation, homeTeam: home.team.abbreviation, startTime: event.date)
            }
            let day = DFSSlateDateScope.selectedDate!
            publishedBoards = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "CFB",
                now: DFSSlateDateScope.day(day).addingTimeInterval(-1), session: session)
            let ids = publishedBoards.reduce(into: Set<String>()) { ids, board in
                if let games = board.gameIDs(in: schedule) { ids.formUnion(games) }
            }
            if !ids.isEmpty { events = events.filter { ids.contains($0.id) } }
        }
        print("[MEM] CFB after events: \(MemoryFootprint.megabytes) MB (\(events.count) events)")
        guard !events.isEmpty else {
            throw NSError(domain: "NCAAFBDFS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No college football games found"])
        }

        // 2. Build team abbreviation -> event ID mapping
        var teamToGameID: [String: String] = [:]
        for event in events {
            for competition in event.competitions {
                for competitor in competition.competitors {
                    teamToGameID[competitor.team.abbreviation] = event.id
                }
            }
        }

        // 3. Build included games
        let includedGames: [DFSSlateGame] = events.compactMap { event in
            guard let competition = event.competitions.first else { return nil }
            guard let away = competition.competitors.first(where: { $0.homeAway == "away" }) else { return nil }
            guard let home = competition.competitors.first(where: { $0.homeAway == "home" }) else { return nil }
            return DFSSlateGame(
                id: event.id,
                awayTeam: away.team.abbreviation,
                homeTeam: home.team.abbreviation,
                startTime: event.date,
                state: competition.status.type.state
            )
        }
        // Carry-over games (previous slate day, until the 4am rollover) are appended
        // after the slate's own games — the slate's date and Main come from
        // the latest slate day, never a carry-over.
        let carryOverIDs: Set<String> = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/New_York") ?? .current
            func slateDay(_ d: Date) -> Date { cal.startOfDay(for: d.addingTimeInterval(-4 * 3600)) }
            guard let latest = events.map({ slateDay($0.date) }).max() else { return [] }
            return Set(events.filter { slateDay($0.date) < latest }.map(\.id))
        }()

        // 4. Collect unique teams from events (limit to teams playing in fetched events)
        let teamRefs = uniqueTeams(from: events)

        // 5. Fetch team rosters and ratings in parallel using TaskGroup
        let players: [DFSPlayer] = try await withThrowingTaskGroup(of: [DFSPlayer].self) { group in
            for team in teamRefs {
                let gameID = teamToGameID[team.abbreviation]
                group.addTask {
                    let ratings = await self.fetchNCAAFBRatings(teamID: team.id)
                    let roster = await self.fetchNCAAFBRoster(
                        teamID: team.id,
                        teamAbbreviation: team.abbreviation,
                        gameID: gameID,
                        ratings: ratings
                    )
                    return roster   // full roster; depth-trimmed after DK salary matching
                }
            }
            var allPlayers: [DFSPlayer] = []
            for try await roster in group {
                allPlayers.append(contentsOf: roster)
            }
            return allPlayers
        }

        let rawPool = deduplicatePlayers(players)
        guard !rawPool.isEmpty else {
            throw NSError(domain: "NCAAFBDFS", code: 2, userInfo: [NSLocalizedDescriptionKey: "No college football players available"])
        }

        // 6. Apply real DraftKings salaries from RotoGrinders where available.
        // Trim to slate depth FIRST, keeping every DK-priced player and
        // capping only the unpriced tail (see trimToSlateDepth) — the caps
        // used to run on last-season projections and cut real DK names.
        print("[MEM] CFB after rosters: \(MemoryFootprint.megabytes) MB (\(players.count) players)")
        let fetchedClassic = await rgSalaries
        let dkClassicSlates = await dkClassicSlatesTask
        let dkShowdownSalaries = await dkShowdownSalariesTask
        // Classic prices only count when they belong to TODAY's games. Once
        // DK posts the next classic slate (Friday's, while Monday's FSU–SMU
        // is still on), the classic feed stops being empty but prices
        // almost none of today's pool — treating that as "classic day"
        // threw "Waiting for salary data" and the live showdown sat on a
        // shimmer. A classic feed that doesn't fit is the same as no
        // classic feed: fall through to the showdown-only path.
        let dayPool = rawPool.filter { !carryOverIDs.contains($0.gameID ?? "") }
        let classicMatches = dayPool.filter { RotoGrindersSalaryProvider.lookupSalary(espnName: $0.name, in: fetchedClassic) != nil }.count
        let classicFits = !fetchedClassic.isEmpty && Double(classicMatches) / Double(max(1, dayPool.count)) > 0.30
        if !fetchedClassic.isEmpty, !classicFits {
            print("[CFB-DFS] Classic feed (\(fetchedClassic.count) prices) matches only \(classicMatches)/\(dayPool.count) of today's pool — treating today as showdown-only")
        }
        let realSalaries: [String: Int] = classicFits ? fetchedClassic : [:]
        let dedupedTrimmed = realSalaries.isEmpty
            ? rawPool
            : trimToSlateDepth(rawPool) { player in
                // Carry-over players have no prices in TODAY's DK feed but
                // must stay in the pool (their contests' lineups + fields
                // reference them) — treat them as kept.
                carryOverIDs.contains(player.gameID ?? "")
                    || RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: realSalaries) != nil
                    || RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: dkShowdownSalaries) != nil
            }
        if dedupedTrimmed.count != rawPool.count {
            print("[CFB-DFS] Pool trimmed \(rawPool.count) → \(dedupedTrimmed.count) (all DK-priced players kept)")
        }
        let deduped = dedupedTrimmed
        var finalPlayers: [DFSPlayer]
        var showdownOnlyDay = false
        if !realSalaries.isEmpty {
            // Gate on the NEW day's players only — carry-over players
            // legitimately have no prices in today's feed.
            let gated = deduped.filter { !carryOverIDs.contains($0.gameID ?? "") }
            let matchCount = gated.filter { RotoGrindersSalaryProvider.lookupSalary(espnName: $0.name, in: realSalaries) != nil }.count
            let matchRate = Double(matchCount) / Double(max(1, gated.count))
            let sameSlate = matchRate > 0.30

            if sameSlate {
                let rgMin = realSalaries.values.min() ?? 3000
                let rgMax = realSalaries.values.max() ?? 10000
                let allProjs = deduped.map { $0.projectedPoints }
                let projMin = allProjs.min() ?? 0
                let projMax = max(projMin + 1, allProjs.max() ?? 50)

                var applied = 0
                var calibrated = 0
                finalPlayers = deduped.map { player in
                    if let realSalary = RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: realSalaries) {
                        applied += 1
                        var matched = DFSPlayer(
                            id: player.id, name: player.name, team: player.team,
                            position: player.position, salary: realSalary,
                            projectedPoints: player.projectedPoints,
                            gameID: player.gameID, injuryStatus: player.injuryStatus
                        )
                        matched.isConfirmedActive = true
                        return matched
                    }
                    // Unmatched player -- calibrate salary to RG range using projection
                    calibrated += 1
                    let projFraction = min(1.0, max(0, (player.projectedPoints - projMin) / (projMax - projMin)))
                    let curved = pow(projFraction, 0.85)
                    let salary = rgMin + Int(curved * Double(rgMax - rgMin))
                    let roundedSalary = (salary / 100) * 100
                    var unmatched = DFSPlayer(
                        id: player.id, name: player.name, team: player.team,
                        position: player.position, salary: max(rgMin, roundedSalary),
                        projectedPoints: player.projectedPoints,
                        gameID: player.gameID, injuryStatus: player.injuryStatus
                    )
                    unmatched.isConfirmedActive = false
                    return unmatched
                }
                print("[CFB-DFS] sameSlate=true (\(matchCount)/\(deduped.count)), applied=\(applied), calibrated=\(calibrated), range=$\(rgMin)-$\(rgMax)")
            } else {
                throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
            }
        } else if !dkShowdownSalaries.isEmpty {
            // Showdown-only day (Labor Day Monday, a lone Friday game): DK
            // runs no classic slate, so the classic feed is empty — but its
            // showdown feed prices the game. Build the pool from that:
            // priced players confirmed at their DK UTIL price, carry-over
            // players untouched, everyone else dropped. Throwing here left
            // the tab on "No NCAAF Games Today" all day and never surfaced
            // the FSU showdown.
            var priced = 0
            finalPlayers = deduped.compactMap { player in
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
                throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
            }
            showdownOnlyDay = true
            print("[CFB-DFS] Showdown-only day: no DK classic slate — \(priced) players priced from the showdown feed")
        } else {
            throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
        }

        // 6b. Real projections from game logs. The roster-stage projection
        // came from ESPN's team athletes/statistics "leaders" endpoint, which
        // returns 1–5 athletes per team (one category), ignores ?season=, and
        // reports bogus games-played (Toney: 82 pass yds ÷ 16 "games" = the
        // 2.1 that showed in the app) — so nearly the whole pool projected
        // 0.0. Game logs give a true per-game FPPG for this season and last.
        print("[MEM] CFB after salaries: \(MemoryFootprint.megabytes) MB (\(finalPlayers.count) players)")
        finalPlayers = await supplementMissingDKContributors(
            into: finalPlayers,
            priced: await RotoGrindersSalaryProvider.shared.fetchPricedEntries(sport: "cfb"),
            teamRefs: teamRefs,
            teamToGameID: teamToGameID,
            slateSalaries: showdownOnlyDay ? dkShowdownSalaries : realSalaries
        )
        let projectedPlayers = await attachGameLogProjections(to: finalPlayers)
        print("[MEM] CFB after game logs: \(MemoryFootprint.megabytes) MB")
        let sortedPlayers = projectedPlayers.sorted(by: { $0.salary > $1.salary })

        // 7. Build tournaments using shared builder
        let slateDate = events.first(where: { !carryOverIDs.contains($0.id) })?.date ?? events.first?.date ?? Date()
        let tournamentID = "cfb-\(DFSSlateDateScope.tournamentKey(dateKey(for: slateDate)))"
        let isSingleGame = includedGames.count == 1

        // DK-style Saturday windows from ET kickoff times. The Main slate
        // is DK-like: every game of the day (noon through the late kicks);
        // Afternoon Only = 3:30ish window onward, Night Only = 7pm onward.
        var etCal = Calendar(identifier: .gregorian)
        etCal.timeZone = TimeZone(identifier: "America/New_York")!
        func kickHourET(_ game: DFSSlateGame) -> Double {
            let comps = etCal.dateComponents([.hour, .minute], from: game.startTime)
            return Double(comps.hour ?? 0) + Double(comps.minute ?? 0) / 60.0
        }

        // MIRROR DK'S SLATE STRUCTURE. DK's classic-slate master is the
        // authority on what Main covers — deriving it from prices was wrong
        // because the aggregate players.json merges EVERY slate that day, so
        // a SHOWDOWN-only game (Week 0's noon UNC@TCU) looked fully priced,
        // stayed in Main, and dragged the Main lock back to noon. DK's own
        // Aug 29 classic is the 3:00pm 7-game slate; UNC@TCU is showdown-only.
        // Extra classic slates ("7:00pm (Night)") become our window slates.
        // DK's team hashtags diverge from ESPN's abbreviations for a lot of
        // schools (NCST/NCSU, JACST/JVST, SSU/SAC, NMST/NMSU), so requiring
        // BOTH sides to match dropped 4 of DK's 7 Aug-29 games. DK publishes
        // each game's kickoff in UTC — identical to ESPN's — so one matching
        // side plus an identical kickoff is a safe identification (a team
        // plays once a day, and two same-time games never share a code).
        func dkMatches(_ game: DFSSlateGame, _ pair: (away: String, home: String, start: Date?)) -> Bool {
            func codesMatch(_ a: String, _ b: String) -> Bool {
                DFSBoardTeamCodes.match(a, b, sport: "CFB")
            }
            let bothMatch = (codesMatch(game.awayTeam, pair.away) && codesMatch(game.homeTeam, pair.home))
                || (codesMatch(game.awayTeam, pair.home) && codesMatch(game.homeTeam, pair.away))
            if bothMatch { return true }
            let oneMatch = codesMatch(game.awayTeam, pair.away) || codesMatch(game.homeTeam, pair.home)
                || codesMatch(game.awayTeam, pair.home) || codesMatch(game.homeTeam, pair.away)
            guard oneMatch, let dkStart = pair.start else { return false }
            return abs(dkStart.timeIntervalSince(game.startTime)) < 300
        }
        func gamesIn(_ slate: RotoGrindersSalaryProvider.DKClassicSlate) -> [DFSSlateGame] {
            if let published = publishedBoards.first(where: { $0.id == "CFB-" + slate.id }),
               let ids = published.gameIDs(in: includedGames) { return includedGames.filter { ids.contains($0.id) } }
            return includedGames.filter { g in slate.games.contains { dkMatches(g, $0) } }
        }

        var coveredGames: [DFSSlateGame] = []
        // Games of DK's primary classic slate — the Main tournaments' scope.
        var primaryGameIDs: [String]? = nil
        var dkWindowSlates: [DFSWindowSlate] = []
        if let primary = dkClassicSlates.first(where: { !gamesIn($0).isEmpty }) {
            coveredGames = gamesIn(primary)
            print("[CFB-DFS] Main slate mirrors DK classic \"\(primary.name)\": \(coveredGames.count)/\(includedGames.count) games")
            // Every OTHER classic slate DK runs today becomes a window slate,
            // titled from its ET start like DK labels them. They need NOT be
            // subsets of the primary: DK's CFB "12:00pm" main covers the noon
            // and 3:30 games only, and the "7:00pm (Night)" slate is a
            // separate set — requiring a subset silently dropped Night Only
            // and left every evening game out of the classic pool (only two
            // showdowns after 7:30pm on a 68-game Saturday). Games a window
            // adds beyond the primary join the covered pool; the Main
            // tournaments stay scoped to the primary's games.
            var startByToken: [String: Double] = [:]
            for slate in dkClassicSlates where slate.id != primary.id {
                let games = gamesIn(slate)
                print("[CFB-DFS] DK classic \"\(slate.name)\": \(slate.games.count) DK games → \(games.count) matched; DK pairs: \(slate.games.prefix(4).map { "\($0.away)@\($0.home) \($0.start.map { etCal.dateComponents([.month, .day, .hour, .minute], from: $0).description } ?? "?")" })")
                guard games.count >= 2, Set(games.map(\.id)) != Set(coveredGames.map(\.id)) else { continue }
                let startHour = slate.start.map { d -> Double in
                    let c = etCal.dateComponents([.hour, .minute], from: d)
                    return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60.0
                } ?? (games.map(kickHourET).min() ?? 0)
                // DK's "10:30pm (Late Night)" is its own set of games (BAY@ASU,
                // TXST@SDSU, CINCY@ARIZ, SJSU@HAW) — not a subset of Night —
                // so it gets its own "Late Night" card like DK's lobby.
                let token = startHour >= 21.5 ? "late"
                    : (startHour >= 18.0 ? "night" : (startHour >= 14.0 ? "aft" : "early"))
                let title: String = {
                    switch token {
                    case "late": return "Late Night"
                    case "night": return "Night Only"
                    case "aft": return "Afternoon Only"
                    default: return "Early Only"
                    }
                }()
                if let existing = startByToken[token], existing <= startHour { continue }
                startByToken[token] = startHour
                dkWindowSlates.removeAll { $0.token == token }
                dkWindowSlates.append(DFSWindowSlate(token: token, title: title, gameIDs: games.map(\.id)))
                print("[CFB-DFS] Window slate \"\(title)\" mirrors DK classic \"\(slate.name)\": \(games.count) games")
            }
            let primaryIDs = Set(coveredGames.map(\.id))
            let windowExtra = includedGames.filter { g in
                !primaryIDs.contains(g.id) && dkWindowSlates.contains { $0.gameIDs.contains(g.id) }
            }
            if !windowExtra.isEmpty {
                print("[CFB-DFS] Window slates add \(windowExtra.count) games beyond DK's main — pool covers \(coveredGames.count + windowExtra.count)")
                primaryGameIDs = coveredGames.map(\.id)
                coveredGames += windowExtra
            }
        } else {
            // No DK classic master (early week, outage) — fall back to the
            // price-coverage heuristic: a game with mostly estimated prices
            // isn't one DK is offering.
            // Showdown-only day: nothing is a Main-slate game — every
            // priced game becomes its own showdown below.
            for game in includedGames where !showdownOnlyDay {
                let gamePlayers = finalPlayers.filter { $0.gameID == game.id }
                guard !gamePlayers.isEmpty else { continue }
                let real = gamePlayers.filter { $0.isConfirmedActive }.count
                if Double(real) / Double(gamePlayers.count) >= 0.5 {
                    coveredGames.append(game)
                } else {
                    print("[CFB-DFS] Slate gate: \(game.awayTeam)@\(game.homeTeam) has only \(real)/\(gamePlayers.count) real DK prices — dropped from slate")
                }
            }
        }
        // Carry-over live games join the covered pool (their players stay
        // scoreable and their contests' window pools resolve) but never the
        // Main slate — scope Main to the slate's own games.
        let carryOverGames = includedGames.filter { g in carryOverIDs.contains(g.id) && !coveredGames.contains(where: { $0.id == g.id }) }
        if !carryOverGames.isEmpty {
            if primaryGameIDs == nil { primaryGameIDs = coveredGames.map(\.id) }
            coveredGames += carryOverGames
            print("[CFB-DFS] Carrying over \(carryOverGames.count) still-live game(s) from the previous slate day")
        }
        guard !coveredGames.isEmpty || showdownOnlyDay else {
            throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
        }
        let coveredIDs = Set(coveredGames.map(\.id))

        // SHOWDOWN-ONLY RESCUE: a game DK leaves off the Main slate can
        // still carry its own DK showdown (UNC@TCU: absent from Main, full
        // 146-player showdown priced). Offer just its single-game contests,
        // priced from the real showdown feed — the game stays out of the
        // main pool, windows, and the main lock.
        var showdownOnlyGames: [DFSSlateGame] = []
        var perGameShowdown: [String: [String: Int]] = [:]
        for game in includedGames where !coveredIDs.contains(game.id) {
            let gamePlayers = sortedPlayers.filter { $0.gameID == game.id }
            guard !gamePlayers.isEmpty else { continue }
            var sdSalaries = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
                sport: "cfb", awayHashtag: game.awayTeam, homeHashtag: game.homeTeam,
                startTime: game.startTime
            )
            // Showdown-only day: the merged showdown feed already priced
            // this game's players — don't let a hashtag mismatch in the
            // per-game lookup drop the only contest of the day.
            if sdSalaries.isEmpty, showdownOnlyDay { sdSalaries = dkShowdownSalaries }
            guard !sdSalaries.isEmpty else { continue }
            let matched = gamePlayers.filter {
                RotoGrindersSalaryProvider.lookupSalary(espnName: $0.name, in: sdSalaries) != nil
            }.count
            let rate = Double(matched) / Double(gamePlayers.count)
            guard rate >= 0.3 else {
                print("[CFB-DFS] Showdown rescue: \(game.awayTeam)@\(game.homeTeam) feed matched only \(matched)/\(gamePlayers.count) — skipping")
                continue
            }
            print("[CFB-DFS] Showdown-only slate for \(game.awayTeam)@\(game.homeTeam): \(sdSalaries.count) DK prices (matched \(matched)/\(gamePlayers.count))")
            showdownOnlyGames.append(game)
            perGameShowdown[game.id] = sdSalaries
        }
        // Covered (classic) games need their OWN DK showdown prices too —
        // without them the single-game pool priced off the classic→showdown
        // curve (PITT@VT: $4K floor and Heintschel $10.1K where DK has a $1K
        // floor and $11K). Carry-over games keep their existing prices.
        await withTaskGroup(of: (String, [String: Int]).self) { group in
            for game in coveredGames where !carryOverIDs.contains(game.id) {
                group.addTask {
                    let sd = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
                        sport: "cfb", awayHashtag: game.awayTeam, homeHashtag: game.homeTeam,
                        startTime: game.startTime
                    )
                    return (game.id, sd)
                }
            }
            for await (gid, sd) in group where !sd.isEmpty { perGameShowdown[gid] = sd }
        }
        let showdownOnlyIDs = Set(showdownOnlyGames.map(\.id))
        if showdownOnlyDay, showdownOnlyGames.isEmpty {
            throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
        }

        // Rescued showdown-only games contribute ONLY players DK actually
        // prices for that game — an unmatched player would fall back to a
        // synthetic salary, which is the estimated-price wall this whole
        // gate exists to prevent.
        let coveredPlayers = sortedPlayers.filter { player in
            let gid = player.gameID ?? ""
            if coveredIDs.contains(gid) { return true }
            guard showdownOnlyIDs.contains(gid), let sd = perGameShowdown[gid] else { return false }
            return RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: sd) != nil
        }
        let showdownExtras = CFBShowdownPricing.additionalPlayers(
            roster: rawPool, classicPool: coveredPlayers, perGameSalaries: perGameShowdown)

        // Windows: DK's own extra classic slates when we have them,
        // otherwise the ET-hour heuristic over the covered games.
        var windowSlates: [DFSWindowSlate] = dkWindowSlates
        if windowSlates.isEmpty {
            let afternoonGames = coveredGames.filter { kickHourET($0) >= 15.0 }
            if afternoonGames.count >= 2, afternoonGames.count < coveredGames.count {
                windowSlates.append(DFSWindowSlate(token: "aft", title: "Afternoon Only", gameIDs: afternoonGames.map(\.id)))
            }
            let nightGames = coveredGames.filter { kickHourET($0) >= 19.0 }
            if nightGames.count >= 2, nightGames.count < afternoonGames.count {
                windowSlates.append(DFSWindowSlate(token: "night", title: "Night Only", gameIDs: nightGames.map(\.id)))
            }
        }

        let (tournaments, sgPlayers) = buildMultiTournamentSlate(
            baseID: tournamentID,
            league: "CFB",
            mainSalaryCap: 50000,
            mainLineupSize: CFBRosterSlots.classic.count,
            mainRosterSlots: CFBRosterSlots.classic,
            isSingleGameSlate: !showdownOnlyDay && coveredGames.count == 1,
            includedGames: coveredGames + showdownOnlyGames,
            mainPlayers: coveredPlayers,
            perGameShowdownSalaries: perGameShowdown.isEmpty ? nil : perGameShowdown,
            // Always save the exact main board. Moving one kickoff to tomorrow
            // must not shrink the contest when today's scoreboard is refreshed.
            mainWindowGameIDs: (primaryGameIDs ?? coveredGames.map(\.id)).filter { !carryOverIDs.contains($0) },
            sgExcludedGameIDs: carryOverIDs,
            windowSlates: windowSlates,
            buildMainSlate: !showdownOnlyDay,
            showdownOnlyPlayers: showdownExtras
        )
        guard !tournaments.isEmpty else {
            throw NSError(domain: "CFBDFS", code: 5, userInfo: [NSLocalizedDescriptionKey: "Waiting for salary data for today's CFB slate"])
        }

        let slate = DFSSlate(
            tournaments: tournaments,
            includedGames: coveredGames + showdownOnlyGames,
            players: coveredPlayers,
            singleGamePlayers: sgPlayers,
            // Lets a pre-lock contest replace a curve-priced server snapshot.
            realShowdownGameIDs: Set(perGameShowdown.keys)
        )
        if !DFSSlateDateScope.isExplicit { NCAAFBSlateCache.shared.set(slate) }
        return slate
    }

    // MARK: - Fetch NCAAFB Events

    /// Fetch college football scoreboards for -1 to +7 days.
    /// College football games are mostly Saturday -- need wider window to catch them.
    /// Prefers live events, then upcoming (nearest date first), then recent post.
    private func fetchNCAAFBEvents() async throws -> [NCAAFBScoreboardEvent] {
        if DFSSlateDateScope.isExplicit {
            let data = try await DFSSlateDateScope.scoreboards(path: "football/college-football/scoreboard?groups=80&limit=500", session: session)
            let events = try data.flatMap { try Self.cfbDecoder.decode(NCAAFBScoreboardResponse.self, from: $0).events }
            return DFSSlateDateScope.events(events, id: { $0.id }, date: { $0.date })
                .sorted { $0.date < $1.date }
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        // Check yesterday through next 7 days (college football is mostly Saturday)
        let dayRange = -1...7
        let datesToCheck = dayRange.compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let dateStrings = datesToCheck.map { dateKey(for: $0) }

        // Fetch all scoreboards in parallel
        let scoreboards: [NCAAFBScoreboardResponse] = await withTaskGroup(of: NCAAFBScoreboardResponse?.self) { group in
            for dk in dateStrings {
                group.addTask {
                    guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/college-football/scoreboard?dates=\(dk)&groups=80&limit=500") else { return nil }
                    guard let (data, response) = try? await self.session.data(from: url),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
                    return try? Self.cfbDecoder.decode(NCAAFBScoreboardResponse.self, from: data)
                }
            }
            var results: [NCAAFBScoreboardResponse] = []
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }

        // Collect all events and deduplicate by ID
        var allEvents: [NCAAFBScoreboardEvent] = []
        for sb in scoreboards {
            allEvents.append(contentsOf: sb.events)
        }
        var seenIDs = Set<String>()
        allEvents = allEvents.filter { seenIDs.insert($0.id).inserted }

        // Categorize events
        var liveEvents: [NCAAFBScoreboardEvent] = []
        var preEvents: [NCAAFBScoreboardEvent] = []
        var postEvents: [NCAAFBScoreboardEvent] = []

        for event in allEvents {
            let hasLive = event.competitions.contains { $0.status.type.state == "in" }
            let hasPre = event.competitions.contains { $0.status.type.state == "pre" }
            let allPost = event.competitions.allSatisfy { $0.status.type.state == "post" }

            if hasLive {
                liveEvents.append(event)
            } else if hasPre {
                preEvents.append(event)
            } else if allPost {
                postEvents.append(event)
            }
        }

        // A live game still running past midnight (Friday's 10:30pm kick at
        // 12:05am Saturday) must not pin the tab to yesterday when a later
        // day already has upcoming games — the user wants Saturday's slate
        // the moment it's Saturday. Yesterday's contests keep settling
        // through the past-settlement sweep, which rebuilds from the event.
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
        // Carry-over: when the tab rolls to the upcoming day while a game
        // from the previous day is still being played, that game rides along
        // (appended AFTER the upcoming day's games) so the previous day's
        // contests keep their pools, live scoring, and lock times. It gets
        // no new contests (sgExcludedGameIDs) and stays out of Main/windows.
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
        func withCarryOver(_ chosen: [NCAAFBScoreboardEvent]) -> [NCAAFBScoreboardEvent] {
            guard let day = chosen.first.map({ slateDayET($0.date) }), day > currentSlateDay else { return chosen }
            let chosenIDs = Set(chosen.map(\.id))
            let carry = previousDayEvents.filter { !chosenIDs.contains($0.id) }
            if !carry.isEmpty { print("[CFB-DFS] Carrying over \(carry.count) game(s) from the current slate day (until 4am ET)") }
            return chosen + carry
        }
        let carryOver: [NCAAFBScoreboardEvent] = []
        if liveIsStale {
            print("[CFB-DFS] Live game(s) from a previous day still running — showing the upcoming day (+\(carryOver.count) carry-over live)")
        }

        // If there are live games, include them AND finished/upcoming games from the same day
        if !liveEvents.isEmpty, !liveIsStale {
            let liveDay = calendar.startOfDay(for: liveEvents.first!.date)
            let sameDayPost = postEvents.filter { calendar.startOfDay(for: $0.date) == liveDay }
            let sameDayPre = preEvents.filter { calendar.startOfDay(for: $0.date) == liveDay }
            let combined = (liveEvents + sameDayPost + sameDayPre).sorted(by: { $0.date < $1.date })
            print("[CFB-DFS] Found \(combined.count) events (live day): \(liveEvents.count) live, \(sameDayPost.count) post, \(sameDayPre.count) pre")
            return combined
        }

        // All-day slate: upcoming (pre) games from the nearest date
        if !preEvents.isEmpty {
            let earliestPreDay = preEvents.map { calendar.startOfDay(for: $0.date) }.filter { !liveIsStale || $0 >= todayStart }.min()!
            let sameDayPost = postEvents.filter { calendar.startOfDay(for: $0.date) == earliestPreDay }
            let sameDayPre = preEvents.filter { calendar.startOfDay(for: $0.date) == earliestPreDay }
            if !sameDayPost.isEmpty {
                let combined = (sameDayPre + sameDayPost).sorted(by: { $0.date < $1.date })
                print("[CFB-DFS] Found \(combined.count) events (pre+post day)")
                return withCarryOver(combined)
            }
            let groupedByDay = Dictionary(grouping: preEvents) { calendar.startOfDay(for: $0.date) }
            if let earliestDay = groupedByDay.keys.sorted().first {
                let dayEvents = (groupedByDay[earliestDay] ?? []).sorted(by: { $0.date < $1.date })
                print("[CFB-DFS] Found \(dayEvents.count) upcoming events")
                return withCarryOver(dayEvents)
            }
            return withCarryOver(preEvents)
        }

        // No live or pre games -- return most recent finished games for settlement
        if !postEvents.isEmpty {
            let groupedByDay = Dictionary(grouping: postEvents) { calendar.startOfDay(for: $0.date) }
            if let mostRecentDay = groupedByDay.keys.sorted().last {
                let dayEvents = (groupedByDay[mostRecentDay] ?? []).sorted(by: { $0.date < $1.date })
                print("[CFB-DFS] Found \(dayEvents.count) recent post events")
                return dayEvents
            }
        }

        return []
    }

    // MARK: - Fetch NCAAFB Roster

    /// ESPN defaults to 100 athletes across all positions. Request the full
    /// roster before filtering, so starters near the end (e.g. Williams) survive.
    func fetchNCAAFBRoster(teamID: String, teamAbbreviation: String, gameID: String?, ratings: [String: (fppg: Double, gamesPlayed: Int)]) async -> [DFSPlayer] {
        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/college-football/teams/\(teamID)/roster?limit=250") else {
            return []
        }

        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return []
        }

        guard let roster = try? JSONDecoder().decode(NCAAFBRosterResponse.self, from: data) else {
            return []
        }

        // No K — DK's college classic (QB/2RB/3WR/FLEX/SFLEX) has no
        // kicker slot, so kickers would be undraftable dead weight.
        let validPositions: Set<String> = ["QB", "RB", "WR", "TE"]
        var players: [DFSPlayer] = []

        // Parse athletes from roster groups
        if let groups = roster.athletes {
            for group in groups {
                guard let items = group.items else { continue }
                for athlete in items {
                    let posAbbr = athlete.position?.abbreviation?.uppercased() ?? ""
                    // Map PK to K for consistency
                    let normalizedPos = posAbbr == "PK" ? "K" : posAbbr
                    guard validPositions.contains(posAbbr) || validPositions.contains(normalizedPos) else { continue }

                    let name = athlete.displayName ?? athlete.fullName ?? athlete.shortName ?? "Player \(athlete.id)"
                    let rating = ratings[athlete.id]
                    let fppg = rating?.fppg ?? 0.0
                    let salary = estimateNCAAFBSalary(position: normalizedPos, fppg: fppg, playerID: athlete.id)
                    let projection = projectNCAAFBPoints(fppg: fppg, position: normalizedPos)

                    // Parse injury status
                    let injuryStatus: String?
                    if let injury = athlete.injuries?.first, let status = injury.status {
                        switch status.lowercased() {
                        case "out": injuryStatus = "O"
                        case "day-to-day": injuryStatus = "GTD"
                        case "questionable": injuryStatus = "Q"
                        case "doubtful": injuryStatus = "D"
                        case "probable": injuryStatus = "P"
                        default: injuryStatus = nil
                        }
                    } else {
                        injuryStatus = nil
                    }

                    players.append(DFSPlayer(
                        id: "cfb-\(athlete.id)",
                        name: name,
                        team: teamAbbreviation,
                        position: normalizedPos,
                        salary: salary,
                        projectedPoints: projection,
                        gameID: gameID,
                        injuryStatus: injuryStatus
                    ))
                }
            }
        }

        // Returns the FULL valid-position roster. Trimming happens in
        // fetchSlate AFTER DK salaries are matched, so a DK-priced player
        // can never be capped out — the old per-position caps here ran on
        // LAST season's projections, which zero out transfers/first-time
        // starters in Week 0 and cut real DK names (Jordan Shipp $7.6K,
        // Jeremy Payne $9.2K went missing from a showdown pool).
        return players
    }

    /// Per-position, per-team depth caps for players DK does NOT price —
    /// keeps the pool near a DK slate's depth without dropping real names.
    private static let cfbRosterCaps = ["QB": 2, "RB": 4, "WR": 5, "TE": 2]

    /// Keep every DK-priced player; fill the rest up to the per-team,
    /// per-position caps by projection.
    private func trimToSlateDepth(_ players: [DFSPlayer], dkPriced: (DFSPlayer) -> Bool) -> [DFSPlayer] {
        var byTeam: [String: [DFSPlayer]] = [:]
        for p in players { byTeam[p.team, default: []].append(p) }
        var out: [DFSPlayer] = []
        for (_, roster) in byTeam {
            let sorted = roster.sorted { $0.projectedPoints > $1.projectedPoints }
            var counts: [String: Int] = [:]
            for player in sorted {
                if dkPriced(player) {
                    out.append(player)
                    counts[player.position, default: 0] += 1
                    continue
                }
                let cap = Self.cfbRosterCaps[player.position] ?? 0
                if (counts[player.position] ?? 0) < cap {
                    out.append(player)
                    counts[player.position, default: 0] += 1
                }
            }
        }
        return out
    }

    // MARK: - Fetch NCAAFB Ratings

    /// Fetch per-player statistics from ESPN and compute DK-style fantasy point averages.
    /// Returns [athleteID: (fppg, gamesPlayed)] for all players on the team.
    private func fetchNCAAFBRatings(teamID: String) async -> [String: (fppg: Double, gamesPlayed: Int)] {
        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/college-football/teams/\(teamID)/athletes/statistics") else {
            return [:]
        }

        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return [:]
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return [:]
        }

        var ratings: [String: (fppg: Double, gamesPlayed: Int)] = [:]

        guard let firstResult = results.first,
              let leaders = firstResult["leaders"] as? [[String: Any]] else {
            return [:]
        }

        for leader in leaders {
            guard let athlete = leader["athlete"] as? [String: Any],
                  let athleteID = athlete["id"] as? String else { continue }
            guard let statistics = leader["statistics"] as? [[String: Any]] else { continue }

            // Parse stats from all sections
            var passYards: Double = 0, passTDs: Double = 0, interceptions: Double = 0
            var rushYards: Double = 0, rushTDs: Double = 0
            var receptions: Double = 0, recYards: Double = 0, recTDs: Double = 0
            var fumblesLost: Double = 0
            var fgMade: Double = 0, patMade: Double = 0
            var gp: Int = 0

            for section in statistics {
                guard let stats = section["stats"] as? [[String: Any]] else { continue }
                for stat in stats {
                    guard let name = stat["name"] as? String,
                          let value = stat["value"] as? Double else { continue }
                    switch name {
                    case "passingYards": passYards = value
                    case "passingTouchdowns": passTDs = value
                    case "interceptions": interceptions = value
                    case "rushingYards": rushYards = value
                    case "rushingTouchdowns": rushTDs = value
                    case "receptions": receptions = value
                    case "receivingYards": recYards = value
                    case "receivingTouchdowns": recTDs = value
                    case "fumblesLost": fumblesLost = value
                    case "fieldGoalsMade": fgMade = value
                    case "extraPointsMade": patMade = value
                    case "gamesPlayed": gp = Int(value)
                    default: break
                    }
                }
            }

            // Compute DK-style fantasy points per game using college football scoring
            // Pass Yard: +0.04, Pass TD: +4.0, INT: -1.0
            // Rush Yard: +0.1, Rush TD: +6.0
            // Reception: +1.0 (PPR), Rec Yard: +0.1, Rec TD: +6.0
            // Fumble Lost: -1.0
            // FG Made: +3.0, PAT Made: +1.0
            let totalFantasyPoints =
                passYards * 0.04 +
                passTDs * 4.0 -
                interceptions * 1.0 +
                rushYards * 0.1 +
                rushTDs * 6.0 +
                receptions * 1.0 +
                recYards * 0.1 +
                recTDs * 6.0 -
                fumblesLost * 1.0 +
                fgMade * 3.0 +
                patMade * 1.0

            let gamesPlayed = max(1, gp)
            let fppg = totalFantasyPoints / Double(gamesPlayed)

            ratings[athleteID] = (fppg: fppg, gamesPlayed: gamesPlayed)
        }

        return ratings
    }

    // MARK: - Salary Estimation

    /// Estimate NCAAFB DFS salary based on position and FPPG rating.
    /// QB: $5,000-$9,000, RB: $3,500-$7,500, WR: $3,000-$7,000,
    /// TE: $2,500-$5,500, K: $3,000-$4,500
    private func estimateNCAAFBSalary(position: String, fppg: Double, playerID: String) -> Int {
        let salary: Int

        switch position {
        case "QB":
            // QB: $5,000-$9,000 based on FPPG
            if fppg >= 25 {
                let fraction = min(1.0, (fppg - 25.0) / 15.0)
                salary = 7500 + Int(fraction * 1500.0)
            } else if fppg >= 15 {
                let fraction = (fppg - 15.0) / 10.0
                salary = 6000 + Int(fraction * 1500.0)
            } else if fppg >= 8 {
                let fraction = (fppg - 8.0) / 7.0
                salary = 5000 + Int(fraction * 1000.0)
            } else {
                salary = 5000
            }

        case "RB":
            // RB: $3,500-$7,500
            if fppg >= 20 {
                let fraction = min(1.0, (fppg - 20.0) / 10.0)
                salary = 6000 + Int(fraction * 1500.0)
            } else if fppg >= 12 {
                let fraction = (fppg - 12.0) / 8.0
                salary = 4500 + Int(fraction * 1500.0)
            } else if fppg >= 5 {
                let fraction = (fppg - 5.0) / 7.0
                salary = 3500 + Int(fraction * 1000.0)
            } else {
                salary = 3500
            }

        case "WR":
            // WR: $3,000-$7,000
            if fppg >= 18 {
                let fraction = min(1.0, (fppg - 18.0) / 10.0)
                salary = 5500 + Int(fraction * 1500.0)
            } else if fppg >= 10 {
                let fraction = (fppg - 10.0) / 8.0
                salary = 4000 + Int(fraction * 1500.0)
            } else if fppg >= 4 {
                let fraction = (fppg - 4.0) / 6.0
                salary = 3000 + Int(fraction * 1000.0)
            } else {
                salary = 3000
            }

        case "TE":
            // TE: $2,500-$5,500
            if fppg >= 12 {
                let fraction = min(1.0, (fppg - 12.0) / 8.0)
                salary = 4000 + Int(fraction * 1500.0)
            } else if fppg >= 6 {
                let fraction = (fppg - 6.0) / 6.0
                salary = 3000 + Int(fraction * 1000.0)
            } else {
                let fraction = max(0, fppg) / 6.0
                salary = 2500 + Int(fraction * 500.0)
            }

        case "K":
            // K: $3,000-$4,500
            if fppg >= 8 {
                let fraction = min(1.0, (fppg - 8.0) / 6.0)
                salary = 3800 + Int(fraction * 700.0)
            } else {
                let fraction = max(0, fppg) / 8.0
                salary = 3000 + Int(fraction * 800.0)
            }

        default:
            salary = 3000
        }

        // Stable per-player jitter +/-100, rounded to $100
        let stableHash = playerID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let jitter = abs(stableHash % 200) - 100
        let rounded = ((salary + jitter + 50) / 100) * 100
        return max(2500, min(9000, rounded))
    }

    // MARK: - Game-Log Projections

    /// Season game-log summary per player, cached for the process. Last
    /// season's line never changes; the current season's re-fetches after
    /// 3h so a Saturday's games flow into next week's projections.
    /// Lock-guarded: the sweep below hits this from dozens of concurrent
    /// tasks (see the BBProjectionCache heap-corruption crash).
    private nonisolated final class GameLogSummaryCache: @unchecked Sendable {
        static let shared = GameLogSummaryCache()
        struct Summary {
            let games: Int; let avgFPTS: Double; let fetchedAt: Date
            /// Date of the most recent game in the log (current season only).
            var lastGame: Date? = nil
        }
        private let lock = NSLock()
        private var store: [String: Summary] = [:]
        /// Last-season summaries never change — persisted so the slate
        /// build pays the ~1,000 last-season fetches once per device, not
        /// once per launch (games-played history is a bot signal now).
        private var persistent: [String: [Double]] = [:]
        private var persistentDirty = false
        private static var fileURL: URL? {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("cfb_gamelog_lastseason_v1.json")
        }
        /// Current-season summaries on disk too ([games, avg, fetchedAt,
        /// lastGame or -1]), honoring the same max age. Without this every
        /// cold launch re-fetched ~1,200 game logs before the CFB tab could
        /// show anything — a late-night open sat loading long enough that
        /// users killed the app (and the burst tripped ESPN's rate limit).
        private var current: [String: [Double]] = [:]
        private var currentDirty = false
        private static var currentFileURL: URL? {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("cfb_gamelog_current_v1.json")
        }
        private init() {
            if let url = Self.fileURL, let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([String: [Double]].self, from: data) {
                persistent = decoded
            }
            if let url = Self.currentFileURL, let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([String: [Double]].self, from: data) {
                let cutoff = Date().timeIntervalSince1970 - 24 * 3600
                current = decoded.filter { $0.value.count == 4 && $0.value[2] > cutoff }
            }
        }
        func get(_ key: String, maxAge: TimeInterval?) -> Summary? {
            lock.lock(); defer { lock.unlock() }
            if let s = store[key] {
                if let maxAge, Date().timeIntervalSince(s.fetchedAt) > maxAge { return nil }
                return s
            }
            // Persisted last-season entries have no age limit.
            if maxAge == nil, let v = persistent[key], v.count == 2 {
                return Summary(games: Int(v[0]), avgFPTS: v[1], fetchedAt: .distantPast)
            }
            if let maxAge, let v = current[key], v.count == 4 {
                let fetchedAt = Date(timeIntervalSince1970: v[2])
                guard Date().timeIntervalSince(fetchedAt) <= maxAge else { return nil }
                let s = Summary(games: Int(v[0]), avgFPTS: v[1], fetchedAt: fetchedAt,
                                lastGame: v[3] < 0 ? nil : Date(timeIntervalSince1970: v[3]))
                store[key] = s
                return s
            }
            return nil
        }
        func set(_ key: String, _ s: Summary, persist: Bool = false, persistCurrent: Bool = false) {
            lock.lock(); defer { lock.unlock() }
            store[key] = s
            if persist, s.games > 0 {
                persistent[key] = [Double(s.games), s.avgFPTS]
                persistentDirty = true
            }
            if persistCurrent {
                current[key] = [Double(s.games), s.avgFPTS, s.fetchedAt.timeIntervalSince1970,
                                s.lastGame?.timeIntervalSince1970 ?? -1]
                currentDirty = true
            }
        }
        func flush() {
            lock.lock(); defer { lock.unlock() }
            if persistentDirty, let url = Self.fileURL,
               let data = try? JSONEncoder().encode(persistent) {
                try? data.write(to: url, options: .atomic)
                persistentDirty = false
            }
            if currentDirty, let url = Self.currentFileURL,
               let data = try? JSONEncoder().encode(current) {
                try? data.write(to: url, options: .atomic)
                currentDirty = false
            }
        }
    }

    /// DK's price is itself a projection: with no game history (transfers,
    /// freshmen, first start) it's the best signal we have. Classic CFB
    /// prices run ~$3,000–$12,000 → ~3.5–24 FPTS.
    private func cfbSalaryImpliedProjection(salary: Int) -> Double {
        let frac = min(1.0, max(0.0, Double(salary - 3000) / 9000.0))
        return 3.5 + pow(frac, 0.9) * 20.5
    }

    private func cfbPositionAverage(_ position: String) -> Double {
        switch position {
        case "QB": return 18.0
        case "RB": return 12.0
        case "WR": return 10.0
        case "TE": return 6.0
        default: return 8.0
        }
    }

    /// Season summary (games, avg FPTS) from the ESPN game log, via cache.
    private func gameLogSummary(playerID: String, position: String, season: Int, isCurrentSeason: Bool) async -> GameLogSummaryCache.Summary {
        let key = "\(playerID)|\(season)"
        let cache = GameLogSummaryCache.shared
        if let hit = cache.get(key, maxAge: isCurrentSeason ? 3 * 3600 : nil) { return hit }
        let provider = ESPNPlayerGameLogProvider(session: session)
        let log = (try? await provider.fetchGameLog(playerID: playerID, position: position, limit: 15, season: season, includeLive: false)) ?? []
        let games = log.count
        let avg = games > 0 ? log.reduce(0.0) { $0 + $1.fantasyPoints } / Double(games) : 0
        // Only COMPLETED games count toward recency. ESPN's log already lists
        // tonight's in-progress game for anyone who has touched the ball, so
        // mid-game the "team's latest game" became tonight and every player
        // without a stat yet read as a DNP — a SYR @ PITT field regenerated
        // during Q2 collapsed onto the ten players with a catch (21 distinct
        // lineups of 2,000). A game that kicked off 5h+ ago is final.
        let completedCutoff = Date().addingTimeInterval(-5 * 3600)
        let summary = GameLogSummaryCache.Summary(games: games, avgFPTS: avg, fetchedAt: Date(),
                                                  lastGame: log.map(\.sortDate).filter { $0 < completedCutoff }.max())
        cache.set(key, summary, persist: !isCurrentSeason, persistCurrent: isCurrentSeason)
        return summary
    }

    /// Recover missing top-eight contributors from a partial roster using
    /// ESPN search, then the more expensive core roster for unresolved teams.
    func supplementMissingDKContributors(
        into players: [DFSPlayer],
        priced: [RotoGrindersSalaryProvider.DKPricedEntry],
        teamRefs: [(id: String, abbreviation: String)],
        teamToGameID: [String: String],
        slateSalaries: [String: Int]
    ) async -> [DFSPlayer] {
        guard !priced.isEmpty else { return players }
        // Match the same school aliases as slate discovery (e.g. UW and WASH).
        // Keep ESPN's own abbreviation for the roster and game lookup.
        func school(_ code: String) -> String { DFSBoardTeamCodes.key(code, sport: "CFB") }
        let teams = Dictionary(grouping: teamRefs) { school($0.abbreviation) }
        let rosterByTeam = Dictionary(grouping: players, by: \.team)

        var gapsByTeam: [String: [RotoGrindersSalaryProvider.DKPricedEntry]] = [:]
        for (key, entries) in Dictionary(grouping: priced, by: { school($0.team) }) {
            guard !key.isEmpty, let matches = teams[key], matches.count == 1, let team = matches.first else { continue }
            let known = Set((rosterByTeam[team.abbreviation] ?? []).map { RotoGrindersSalaryProvider.normalizeName($0.name) })
            let contributors = entries.sorted { $0.salary > $1.salary }.prefix(8)
            let missing = contributors.filter { !known.contains($0.normalizedName) }
            if !missing.isEmpty { gapsByTeam[team.id] = Array(missing) }
        }
        guard !gapsByTeam.isEmpty else { return players }
        let abbrevByID = Dictionary(teamRefs.map { ($0.id, $0.abbreviation) }, uniquingKeysWith: { a, _ in a })
        func price(_ entry: RotoGrindersSalaryProvider.DKPricedEntry, espnName: String) -> Int {
            // Price from THIS slate's salary map, exactly like every roster
            // player. The merged priced list carries the highest DK price
            // across the day's slates — Underwood's $9,800 showdown FLEX
            // price landed on the $6,700 classic slate (Sep 12 2026).
            // Showdown builds re-price by name.
            RotoGrindersSalaryProvider.lookupSalary(espnName: espnName, in: slateSalaries)
                ?? RotoGrindersSalaryProvider.lookupSalary(espnName: entry.name, in: slateSalaries)
                ?? entry.salary
        }

        // Phase A: one ESPN search per missing player (cheap — every team
        // on the slate can be covered). The team-capped core fallback below
        // dropped Michigan entirely once Underwood's classic price fell
        // below the six highest-priced gaps elsewhere.
        let searchWanted: [(teamID: String, entry: RotoGrindersSalaryProvider.DKPricedEntry)] = gapsByTeam
            .flatMap { teamID, entries in entries.map { (teamID, $0) } }
            .sorted { $0.1.salary > $1.1.salary }
            .prefix(48)
            .map { $0 }
        var added: [DFSPlayer] = await withTaskGroup(of: DFSPlayer?.self) { group in
            for item in searchWanted {
                let abbrev = abbrevByID[item.teamID] ?? ""
                let gameID = teamToGameID[abbrev]
                group.addTask {
                    guard let hit = await self.searchCFBAthlete(name: item.entry.name, teamID: item.teamID) else { return nil }
                    var p = DFSPlayer(
                        id: "cfb-\(hit.id)", name: hit.name, team: abbrev,
                        position: item.entry.position.isEmpty ? "WR" : item.entry.position,
                        salary: price(item.entry, espnName: hit.name), projectedPoints: 0,
                        gameID: gameID, injuryStatus: nil
                    )
                    p.isConfirmedActive = true
                    return p
                }
            }
            var acc: [DFSPlayer] = []
            for await p in group { if let p { acc.append(p) } }
            return acc
        }
        for (abbrev, hits) in Dictionary(grouping: added, by: \.team) {
            guard let teamID = teams[school(abbrev)]?.first?.id else { continue }
            let resolvedKeys = Set(hits.map { RotoGrindersSalaryProvider.normalizeName($0.name) })
            gapsByTeam[teamID] = gapsByTeam[teamID]?.filter { !resolvedKeys.contains($0.normalizedName) }
            if gapsByTeam[teamID]?.isEmpty == true { gapsByTeam[teamID] = nil }
        }

        // Phase B: whatever search couldn't place, resolve from the team's
        // core athletes list. Capped — this path is ~110 requests per team.
        let teamsToFix = gapsByTeam.keys.sorted { (gapsByTeam[$0]?.first?.salary ?? 0) > (gapsByTeam[$1]?.first?.salary ?? 0) }.prefix(6)
        let coreAdded: [DFSPlayer] = await withTaskGroup(of: [DFSPlayer].self) { group in
            for teamID in teamsToFix {
                guard let wanted = gapsByTeam[teamID] else { continue }
                let abbrev = abbrevByID[teamID] ?? ""
                let gameID = teamToGameID[abbrev]
                group.addTask {
                    let athletes = await self.fetchCFBCoreAthletes(teamID: teamID)
                    guard !athletes.isEmpty else { return [] }
                    var out: [DFSPlayer] = []
                    for entry in wanted {
                        guard let match = athletes.first(where: {
                            RotoGrindersSalaryProvider.normalizeName($0.name) == entry.normalizedName
                        }) else { continue }
                        var p = DFSPlayer(
                            id: "cfb-\(match.id)", name: match.name, team: abbrev,
                            position: entry.position.isEmpty ? match.position : entry.position,
                            salary: price(entry, espnName: match.name), projectedPoints: 0,
                            gameID: gameID, injuryStatus: match.injuryStatus
                        )
                        p.isConfirmedActive = true
                        out.append(p)
                    }
                    return out
                }
            }
            var acc: [DFSPlayer] = []
            for await batch in group { acc.append(contentsOf: batch) }
            return acc
        }
        let addedIDs = Set(added.map(\.id))
        added.append(contentsOf: coreAdded.filter { !addedIDs.contains($0.id) })
        guard !added.isEmpty else {
            print("[CFB-DFS] Roster gap: \(gapsByTeam.values.map(\.count).reduce(0, +)) DK-priced contributor(s) unmatched, none resolvable from the core API")
            return players
        }
        print("[CFB-DFS] Roster gap filled from core API: \(added.map { "\($0.name) (\($0.team) \(String($0.salary)))" }.joined(separator: ", "))")
        var seen = Set(players.map(\.id))
        return players + added.filter { seen.insert($0.id).inserted }
    }

    /// Core-API athlete list for one team (id, name, position, injury).
    /// The list endpoint returns refs only, so each athlete costs a fetch —
    /// used sparingly, for teams whose site roster is demonstrably short.
    /// ESPN's site search resolves a college player by name in one request
    /// (id, display name, team). Accepts only college-football hits whose
    /// team relationship matches `teamID`, so a same-named player at
    /// another school can't be pulled onto this roster.
    private func searchCFBAthlete(name: String, teamID: String) async -> (id: String, name: String)? {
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
        let wantedKey = RotoGrindersSalaryProvider.normalizeName(name)
        for item in items {
            guard (item["league"] as? String) == "college-football",
                  let id = item["id"] as? String,
                  let displayName = item["displayName"] as? String else { continue }
            let teams = (item["teamRelationships"] as? [[String: Any]]) ?? []
            let onTeam = teams.contains { (($0["core"] as? [String: Any])?["id"] as? String) == teamID }
            guard onTeam else { continue }
            let key = RotoGrindersSalaryProvider.normalizeName(displayName)
            if key == wantedKey || RotoGrindersSalaryProvider.stripNameSuffix(key) == RotoGrindersSalaryProvider.stripNameSuffix(wantedKey) {
                return (id, displayName)
            }
        }
        return nil
    }

    private func fetchCFBCoreAthletes(teamID: String) async -> [(id: String, name: String, position: String, injuryStatus: String?)] {
        let year = Calendar.current.component(.year, from: Date())
        guard let listURL = URL(string: "https://sports.core.api.espn.com/v2/sports/football/leagues/college-football/seasons/\(year)/teams/\(teamID)/athletes?limit=250"),
              let (data, response) = try? await session.data(from: listURL),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        let refs = items.compactMap { ($0["$ref"] as? String)?.replacingOccurrences(of: "http://", with: "https://") }
        var out: [(id: String, name: String, position: String, injuryStatus: String?)] = []
        for chunk in stride(from: 0, to: refs.count, by: 16).map({ Array(refs[$0..<min($0 + 16, refs.count)]) }) {
            let fetched: [(id: String, name: String, position: String, injuryStatus: String?)?] = await withTaskGroup(of: (id: String, name: String, position: String, injuryStatus: String?)?.self) { group in
                for ref in chunk {
                    group.addTask {
                        guard let url = URL(string: ref),
                              let (d, r) = try? await self.session.data(from: url),
                              let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode),
                              let a = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                              let id = a["id"] as? String,
                              let name = (a["displayName"] as? String) ?? (a["fullName"] as? String) else { return nil }
                        let pos = ((a["position"] as? [String: Any])?["abbreviation"] as? String) ?? ""
                        return (id: id, name: name, position: pos, injuryStatus: nil)
                    }
                }
                var acc: [(id: String, name: String, position: String, injuryStatus: String?)?] = []
                for await r in group { acc.append(r) }
                return acc
            }
            out.append(contentsOf: fetched.compactMap { $0 })
        }
        return out
    }

    /// Projection rules (user-directed, Sep 2026 — "the average game total
    /// is a better estimate right now"):
    ///   1. Any current-season games → projection IS this season's per-game
    ///      average. No blending, no regression: a backup QB's two snaps
    ///      in week 1 say more about his role than his $7,700 price or his
    ///      last-season line ever will (Sam Huard projected 10.9 off the
    ///      blend; his real average was a fraction of that).
    ///   2. Zero games while his TEAM has played this season → he didn't
    ///      dress or didn't touch the ball: a DNP risk, projected at 25%
    ///      of the salary-implied number rather than the full thing.
    ///   3. Team hasn't played yet → last season's average regressed toward
    ///      the salary-implied projection, or salary-implied alone.
    /// Runs 32 requests wide; the cache makes every later slate load free.
    private func attachGameLogProjections(to players: [DFSPlayer]) async -> [DFSPlayer] {
        let currentSeason = Calendar.current.component(.year, from: Date())
        let salaryFloor = players.map(\.salary).min() ?? 0

        // Phase 1: this season's summary for every non-floor player.
        var curByID: [String: GameLogSummaryCache.Summary] = [:]
        let fetchable = players.filter { $0.salary > salaryFloor }
        for chunk in stride(from: 0, to: fetchable.count, by: 32).map({ Array(fetchable[$0..<min($0 + 32, fetchable.count)]) }) {
            let results: [(String, GameLogSummaryCache.Summary)] = await withTaskGroup(of: (String, GameLogSummaryCache.Summary).self) { group in
                for player in chunk {
                    group.addTask {
                        (player.id, await self.gameLogSummary(playerID: player.id, position: player.position, season: currentSeason, isCurrentSeason: true))
                    }
                }
                var out: [(String, GameLogSummaryCache.Summary)] = []
                for await r in group { out.append(r) }
                return out
            }
            for (id, s) in results { curByID[id] = s }
            if curByID.count % 320 < 32 { print("[MEM] CFB game logs \(curByID.count)/\(fetchable.count): \(MemoryFootprint.megabytes) MB") }
        }

        // Which teams have actually played this season (any rostered player
        // with a logged game). Distinguishes "backup who didn't play" from
        // "team's opener is this week".
        var teamsPlayed = Set<String>()
        for player in players where (curByID[player.id]?.games ?? 0) > 0 {
            teamsPlayed.insert(player.team)
        }
        // Per team: how many 2026 games it has played (max over its players)
        // and when its most recent one was. A player on a team with 2+ games
        // whose own last game predates the team's latest missed that game —
        // injured or benched — and is treated exactly like a DNP: never a
        // starter/contributor, never in a bot lineup. Week-2 request: bots
        // only roster players who actually played in weeks 0–1.
        var teamGames: [String: Int] = [:]
        var teamLatest: [String: Date] = [:]
        for player in players {
            guard let cur = curByID[player.id], cur.games > 0 else { continue }
            teamGames[player.team] = max(teamGames[player.team] ?? 0, cur.games)
            if let d = cur.lastGame, d > (teamLatest[player.team] ?? .distantPast) { teamLatest[player.team] = d }
        }
        // "Active" for bots = played the team's latest completed game AND
        // actually produces: a backup QB who threw two garbage-time passes
        // has a 2026 log too, and DK prices backups high (Odom $9,000,
        // Geriner $9,400, nine QBs at $6,000 on SYR @ PITT). This season's
        // per-game average is the tell — real contributors average well
        // above 2 FPTS; clipboard holders sit near zero.
        let activeAvgFloor = 2.5
        func producesThisSeason(_ p: DFSPlayer) -> Bool {
            guard let cur = curByID[p.id], cur.games > 0 else { return false }
            // First game of the season: no average yet — DK's price stands in.
            if (teamGames[p.team] ?? 0) <= 1 { return true }
            // Punt-priced skill players who've touched the ball are real
            // showdown plays (a $1,400 WR with a catch a game); the floor is
            // for backups DK prices like starters, not for the bottom of
            // the board. QBs never punt-qualify.
            if p.salary <= 2600, p.position != "QB", cur.avgFPTS >= 0.5 { return true }
            return cur.avgFPTS >= activeAvgFloor
        }
        func playedLatest(_ p: DFSPlayer) -> Bool {
            guard let cur = curByID[p.id], cur.games > 0 else { return false }
            guard (teamGames[p.team] ?? 0) >= 2, let latest = teamLatest[p.team] else { return true }
            guard let mine = cur.lastGame else { return true }
            return mine >= latest.addingTimeInterval(-36 * 3600)
        }
        // Safety valve: if the strict rule leaves a team with fewer than 9
        // contributors (a bots' showdown pool needs ~18 across two teams),
        // let that team's players miss the latest game, but not a longer
        // absence. The valve used to drop recency entirely, so a thin team
        // (Colorado, Oct 24: seven priced players in its latest game)
        // brought back a QB who hadn't played since September.
        func playedRecentWeeks(_ p: DFSPlayer) -> Bool {
            guard (teamGames[p.team] ?? 0) >= 2, let latest = teamLatest[p.team],
                  let mine = curByID[p.id]?.lastGame else { return true }
            return mine >= latest.addingTimeInterval(-10 * 86400)
        }
        // One quarterback per team: whoever played the team's latest game,
        // then the best season average. DK prices the backup like a starter
        // (Odom $9,000 next to Angeli $10,400) and a package-role QB clears
        // the production floor, but nobody rosters him in a real field.
        // Average alone kept a September starter who's been out since
        // (Julian Lewis, 8% of the Oct 24 Night field, DNP) over the QB
        // who replaced him (Isaac Wilson, 0%).
        var topQBByTeam: [String: String] = [:]
        var topQBRank: [String: (latest: Bool, avg: Double)] = [:]
        for p in players where p.position == "QB" {
            guard let cur = curByID[p.id], cur.games > 0 else { continue }
            let mine = (latest: playedLatest(p), avg: cur.avgFPTS)
            if let e = topQBRank[p.team],
               (e.latest && !mine.latest) || (e.latest == mine.latest && e.avg >= mine.avg) { continue }
            topQBByTeam[p.team] = p.id
            topQBRank[p.team] = mine
        }
        var strictCountByTeam: [String: Int] = [:]
        for p in players where playedLatest(p) && producesThisSeason(p) { strictCountByTeam[p.team, default: 0] += 1 }
        func playedThisSeason(_ p: DFSPlayer) -> Bool {
            guard producesThisSeason(p) else { return false }
            if p.position == "QB", let top = topQBByTeam[p.team], top != p.id { return false }
            if (strictCountByTeam[p.team] ?? 0) >= 9 { return playedLatest(p) }
            return playedRecentWeeks(p)
        }

        // Phase 2: last season for EVERY priced player. Projection rule 3
        // only needs it for unplayed teams, but the bots now weight by
        // games-played history (a proven starter with a full season of
        // logs vs. a one-game wonder), so it's fetched for all — persisted
        // on disk after the first load, so this is a one-time cost.
        let needLast = fetchable
        var lastByID: [String: GameLogSummaryCache.Summary] = [:]
        for chunk in stride(from: 0, to: needLast.count, by: 32).map({ Array(needLast[$0..<min($0 + 32, needLast.count)]) }) {
            let results: [(String, GameLogSummaryCache.Summary)] = await withTaskGroup(of: (String, GameLogSummaryCache.Summary).self) { group in
                for player in chunk {
                    group.addTask {
                        (player.id, await self.gameLogSummary(playerID: player.id, position: player.position, season: currentSeason - 1, isCurrentSeason: false))
                    }
                }
                var out: [(String, GameLogSummaryCache.Summary)] = []
                for await r in group { out.append(r) }
                return out
            }
            for (id, s) in results { lastByID[id] = s }
        }
        GameLogSummaryCache.shared.flush()

        var projections: [String: Double] = [:]
        for player in players {
            let implied = cfbSalaryImpliedProjection(salary: player.salary)
            let proj: Double
            if player.salary <= salaryFloor {
                // Slate-floor price: the price already says "unlikely to matter".
                proj = teamsPlayed.contains(player.team) ? implied * 0.25 : implied
            } else if let cur = curByID[player.id], cur.games > 0 {
                proj = cur.avgFPTS                                   // rule 1
            } else if teamsPlayed.contains(player.team) {
                proj = implied * 0.25                                // rule 2
            } else if let last = lastByID[player.id], last.games > 0 {
                let wLast = Double(last.games) / Double(last.games + 2)
                proj = last.avgFPTS * wLast + implied * (1 - wLast)  // rule 3
            } else {
                proj = implied
            }
            projections[player.id] = max(0, (proj * 10).rounded() / 10)
        }

        // Depth-chart starters. ESPN publishes no college depth charts, so
        // the chart is inferred per team + position: QB1, RB1–2, WR1–3, TE1.
        // Teams that have played this season rank by per-game average (a
        // player with no 2026 game can't be a starter there — that's the
        // week-1 backup who threw one pass); teams playing their opener rank
        // by DK price, which is DK's own read of the depth chart. Only these
        // players are `isConfirmedActive`, and the bot generator's football
        // pool drafts confirmed players exclusively — bots stop rostering
        // third-string backs and $4K DNPs as cap fillers.
        let starterSlots: [String: Int] = ["QB": 1, "RB": 2, "WR": 3, "TE": 1]
        var starterIDs = Set<String>()
        let priced = players.filter { $0.salary > salaryFloor }
        let byTeamPos = Dictionary(grouping: priced) { "\($0.team)|\($0.position)" }
        for (key, group) in byTeamPos {
            let position = key.split(separator: "|").last.map(String.init) ?? ""
            guard let slots = starterSlots[position] else { continue }
            let team = group.first?.team ?? ""
            let ranked: [DFSPlayer]
            if teamsPlayed.contains(team) {
                ranked = group
                    .filter { playedThisSeason($0) }
                    .sorted { a, b in
                        let pa = curByID[a.id]?.avgFPTS ?? 0, pb = curByID[b.id]?.avgFPTS ?? 0
                        return pa != pb ? pa > pb : a.salary > b.salary
                    }
            } else {
                ranked = group.sorted { a, b in
                    a.salary != b.salary ? a.salary > b.salary
                        : (lastByID[a.id]?.avgFPTS ?? 0) > (lastByID[b.id]?.avgFPTS ?? 0)
                }
            }
            for p in ranked.prefix(slots) { starterIDs.insert(p.id) }
        }
        // Widen from "depth starters" to "contributors": a showdown pool of
        // ~14 starters collapsed the 2,000-bot field onto 100–270 unique
        // lineups (refused as degenerate, so no field was ever saved and
        // every device regenerated its own). Played teams add anyone with
        // a 2026 stat line averaging 4+ FPTS (rotation backs, WR4, TE2);
        // opener teams add the next-priced skill players up to 12 per team.
        var contributorIDs = starterIDs
        let byTeam = Dictionary(grouping: priced.filter { starterSlots[$0.position] != nil }) { $0.team }
        for (team, group) in byTeam {
            if teamsPlayed.contains(team) {
                for p in group where playedThisSeason(p) && (curByID[p.id]?.avgFPTS ?? 0) >= 4.0 {
                    contributorIDs.insert(p.id)
                }
            } else {
                let bySalary = group.sorted { a, b in
                    a.salary != b.salary ? a.salary > b.salary
                        : (lastByID[a.id]?.avgFPTS ?? 0) > (lastByID[b.id]?.avgFPTS ?? 0)
                }
                for p in bySalary.prefix(12) { contributorIDs.insert(p.id) }
            }
        }
        // One quarterback per team, full stop. The "top-12 priced" widening
        // for opener teams (and a 4+ avg on a played team) let a backup QB
        // in as a contributor — Leinart (SMU, $6,000) landed in 28% of
        // showdown bot lineups as cheap "value". Keep only the best QB per
        // team: per-game average where the team has played, DK price
        // otherwise.
        for (team, group) in byTeam {
            let qbs = group.filter { $0.position == "QB" && contributorIDs.contains($0.id) }
            guard qbs.count > 1 else { continue }
            let keep: DFSPlayer? = teamsPlayed.contains(team)
                ? qbs.max { a, b in
                    let pa = curByID[a.id]?.avgFPTS ?? 0, pb = curByID[b.id]?.avgFPTS ?? 0
                    return pa != pb ? pa < pb : a.salary < b.salary
                }
                : qbs.max { a, b in a.salary != b.salary ? a.salary < b.salary : (lastByID[a.id]?.avgFPTS ?? 0) < (lastByID[b.id]?.avgFPTS ?? 0) }
            for qb in qbs where qb.id != keep?.id { contributorIDs.remove(qb.id) }
        }
        starterIDs = contributorIDs

        let updated = players.map { player -> DFSPlayer in
            let isStarter = starterIDs.contains(player.id)
            // Games with a stat line, this season + last — the bots'
            // "proven volume" signal (see DFSBotGenerator CFB showdown weighting).
            let history = (curByID[player.id]?.games ?? 0) + (lastByID[player.id]?.games ?? 0)
            // `playedRecently` = has a 2026 game AND didn't miss the team's
            // latest one. Teams yet to play their opener can't be judged —
            // they keep the default (true) and the price-ranked depth chart.
            let active = teamsPlayed.contains(player.team) ? playedThisSeason(player) : true
            guard let proj = projections[player.id] else {
                var copy = player
                copy.isConfirmedActive = isStarter
                copy.playedRecently = active
                copy.gamesPlayed = history
                return copy
            }
            var copy = DFSPlayer(
                id: player.id, name: player.name, team: player.team,
                position: player.position, salary: player.salary,
                projectedPoints: proj,
                gameID: player.gameID, injuryStatus: player.injuryStatus
            )
            copy.isConfirmedActive = isStarter
            copy.playedRecently = active
            copy.gamesPlayed = history
            return copy
        }
        let nonZero = updated.filter { $0.projectedPoints > 0 }.count
        let teamsWithStarters = Set(updated.filter(\.isConfirmedActive).map(\.team)).count
        let benched = updated.filter { teamsPlayed.contains($0.team) && !$0.playedRecently }.count
        print("[CFB-DFS] Game-log projections: \(nonZero)/\(updated.count) players projected > 0; depth starters \(starterIDs.count) across \(teamsWithStarters) teams (\(teamsPlayed.count) teams have 2026 games); \(benched) players on played teams excluded as DNP/missed-latest")
        return updated
    }

    // MARK: - Projection

    /// Project fantasy points based on FPPG with regression toward position average.
    private func projectNCAAFBPoints(fppg: Double, position: String) -> Double {
        guard fppg > 0 else { return 0.0 }
        let positionAvg: Double
        switch position {
        case "QB": positionAvg = 18.0
        case "RB": positionAvg = 12.0
        case "WR": positionAvg = 10.0
        case "TE": positionAvg = 6.0
        case "K": positionAvg = 7.0
        default: positionAvg = 8.0
        }
        // 85% actual FPPG + 15% position average (mild regression)
        let projected = fppg * 0.85 + positionAvg * 0.15
        return (projected * 10).rounded() / 10
    }

    // MARK: - Helpers

    private func uniqueTeams(from events: [NCAAFBScoreboardEvent]) -> [(id: String, abbreviation: String)] {
        var seen = Set<String>()
        var result: [(id: String, abbreviation: String)] = []

        for event in events {
            for competition in event.competitions {
                for competitor in competition.competitors {
                    let id = competitor.team.id
                    guard seen.insert(id).inserted else { continue }
                    result.append((id: id, abbreviation: competitor.team.abbreviation))
                }
            }
        }

        return result
    }

    private func deduplicatePlayers(_ players: [DFSPlayer]) -> [DFSPlayer] {
        var seen = Set<String>()
        return players.filter { seen.insert($0.id).inserted }
    }

    private func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

/// A CFB slate belongs to its submitted event IDs, even if a game moves
/// to a different ESPN date. Placeholders carry no evidence of finality.
nonisolated enum CFBContestScope {
    static func games(ids: [String], in schedule: [DFSSlateGame] = []) -> [DFSSlateGame] {
        guard !ids.isEmpty, Set(ids).count == ids.count,
              ids.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return [] }
        return ids.map { id in
            schedule.first { $0.id == id } ?? DFSSlateGame(
                id: id, awayTeam: "", homeTeam: "", startTime: .distantPast, state: "unknown")
        }
    }

    static func covers(_ ids: [String], snapshot: DFSScoreSnapshot) -> Bool {
        !ids.isEmpty && snapshot.allGamesFinal && Set(ids) == Set(snapshot.gameLiveInfo.keys)
            && snapshot.gameLiveInfo.values.allSatisfy { $0.state == "post" && !$0.isPostponed }
    }
}

// MARK: - NCAAFB Live Scoring Provider

nonisolated struct ESPNNCAAFBDFSLiveScoringProvider: DFSLiveScoringProvider, Sendable {
    private let session: URLSession

    private static let cfbDecoder: JSONDecoder = {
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
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "Unsupported CFB date: \(value)"))
        }
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// DraftKings College Football Scoring (same as NFL):
    /// - Pass Yard: +0.04 pts per yard
    /// - Pass TD: +4.0 pts
    /// - Interception thrown: -1.0 pt
    /// - Rush Yard: +0.1 pts per yard
    /// - Rush TD: +6.0 pts
    /// - Reception: +1.0 pt (PPR)
    /// - Receiving Yard: +0.1 pts per yard
    /// - Receiving TD: +6.0 pts
    /// - Fumble Lost: -1.0 pt
    /// - 2PT Conversion: +2.0 pts
    /// - FG Made: 0–39 yards +3, 40–49 +4, 50+ +5
    /// - PAT Made: +1.0 pt
    @concurrent func fetchScoreSnapshot(for games: [DFSSlateGame]) async throws -> DFSScoreSnapshot {
        var pointsByPlayerID: [String: Double] = [:]
        var statsByPlayerID: [String: DFSPlayerLiveStats] = [:]
        var gameLiveInfo: [String: DFSGameLiveInfo] = [:]
        var allGamesFinal = true

        guard !games.isEmpty else {
            return DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: false)
        }

        // Fetch all game summaries in parallel
        let gameResults: [(String, DFSGameLiveInfo, [(String, Double, DFSPlayerLiveStats)], Bool)] =
            await withTaskGroup(of: (String, DFSGameLiveInfo, [(String, Double, DFSPlayerLiveStats)], Bool)?.self) { group in
                for game in games {
                    group.addTask {
                        guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/football/college-football/summary?event=\(game.id)") else {
                            return nil
                        }

                        guard let (data, response) = try? await self.session.data(from: url),
                              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            return nil
                        }

                        guard let header = payload["header"] as? [String: Any],
                              let competition = (header["competitions"] as? [[String: Any]])?.first,
                              competition["id"] as? String == game.id,
                              let status = competition["status"] as? [String: Any],
                              let type = status["type"] as? [String: Any] else { return nil }
                        let gameInfo = self.extractGameLiveInfo(fromSummaryPayload: payload, game: game)
                        let gameFinal = type["completed"] as? Bool == true
                            && type["name"] as? String == "STATUS_FINAL" && gameInfo.state == "post"
                        let gameStatus = self.buildGameStatus(period: gameInfo.period, clock: gameInfo.clock, state: gameInfo.state)

                        // Extract player stats from boxscore
                        let playerResults = self.extractFootballPlayerStats(
                            fromSummaryPayload: payload,
                            gameStatus: gameStatus,
                            gameFinal: gameFinal
                        )

                        return (game.id, gameInfo, playerResults,
                                gameFinal && !playerResults.isEmpty && footballFinalBoxScoreIsComplete(payload))
                    }
                }

                var collected: [(String, DFSGameLiveInfo, [(String, Double, DFSPlayerLiveStats)], Bool)] = []
                for await result in group {
                    if let result { collected.append(result) }
                }
                return collected
            }

        for (gameID, info, playerResults, isFinal) in gameResults {
            gameLiveInfo[gameID] = info
            if !isFinal { allGamesFinal = false }
            for (playerID, fantasy, stats) in playerResults {
                pointsByPlayerID[playerID] = fantasy
                var tagged = stats
                tagged.gameID = gameID
                statsByPlayerID[playerID] = tagged
            }
        }

        if gameResults.count != games.count { allGamesFinal = false }

        return DFSScoreSnapshot(
            playerFantasyPoints: pointsByPlayerID,
            playerLiveStats: statsByPlayerID,
            gameLiveInfo: gameLiveInfo,
            allGamesFinal: allGamesFinal
        )
    }

    // MARK: - Extract Game Info

    nonisolated private func extractGameLiveInfo(fromSummaryPayload payload: [String: Any], game: DFSSlateGame) -> DFSGameLiveInfo {
        var awayTeam = game.awayTeam, homeTeam = game.homeTeam
        var awayScore = 0
        var homeScore = 0
        var clock = "0:00"
        var period = 1
        var state = "pre"

        if let header = payload["header"] as? [String: Any],
           let competitions = header["competitions"] as? [[String: Any]],
           let competition = competitions.first {

            if let status = competition["status"] as? [String: Any],
               let typeInfo = status["type"] as? [String: Any],
               let stateStr = typeInfo["state"] as? String {
                state = stateStr
            }

            if let status = competition["status"] as? [String: Any] {
                clock = status["displayClock"] as? String ?? "0:00"
                period = status["period"] as? Int ?? 1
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
            clock: clock,
            period: period,
            state: state,
            sportType: "cfb"
        )
    }

    // MARK: - Build Game Status

    nonisolated private func buildGameStatus(period: Int, clock: String, state: String) -> String {
        if state == "post" { return "Final" }
        if state == "pre" { return "Pre" }
        if period == 2 && clock == "0:00" { return "Half" }
        let periodLabel: String
        if period <= 4 {
            periodLabel = "Q\(period)"
        } else {
            let otNum = period - 4
            periodLabel = otNum == 1 ? "OT" : "OT\(otNum)"
        }
        return "\(periodLabel) \(clock)"
    }

    // MARK: - Extract Football Player Stats

    /// Parse boxscore from ESPN summary for college football.
    /// ESPN football summaries have stat categories: passing, rushing, receiving, kicking.
    /// Each category has labels (column headers) and athletes with stat arrays.
    nonisolated private func extractFootballPlayerStats(
        fromSummaryPayload payload: [String: Any],
        gameStatus: String,
        gameFinal: Bool
    ) -> [(String, Double, DFSPlayerLiveStats)] {
        guard let boxscore = payload["boxscore"] as? [String: Any],
              let players = boxscore["players"] as? [[String: Any]] else {
            return []
        }

        // Accumulate stats per athlete across all categories (passing, rushing, receiving, kicking)
        struct AccumulatedStats {
            var name: String = ""
            var team: String = ""
            var passYards: Int = 0
            var passTDs: Int = 0
            var interceptions: Int = 0
            var completions: Int = 0
            var passAttempts: Int = 0
            var carries: Int = 0
            var rushYards: Int = 0
            var rushTDs: Int = 0
            var receptions: Int = 0
            var recYards: Int = 0
            var recTDs: Int = 0
            var targets: Int = 0
            var fumblesLost: Int = 0
            var fgMade: Int = 0
            var fgAttempted: Int = 0
            var patMade: Int = 0
            var patAttempted: Int = 0
            var returnTDs: Int = 0
        }

        var accumulated: [String: AccumulatedStats] = [:]

        for teamBlock in players {
            guard let statistics = teamBlock["statistics"] as? [[String: Any]] else { continue }
            let blockTeam = (teamBlock["team"] as? [String: Any])?["abbreviation"] as? String ?? ""
            for statCategory in statistics {
                guard let categoryName = statCategory["name"] as? String,
                      let labels = statCategory["labels"] as? [String],
                      let athletes = statCategory["athletes"] as? [[String: Any]] else { continue }

                var labelIndex: [String: Int] = [:]
                for (i, label) in labels.enumerated() {
                    labelIndex[label.uppercased()] = i
                }

                let category = categoryName.lowercased()

                for athlete in athletes {
                    guard let athleteInfo = athlete["athlete"] as? [String: Any],
                          let athleteID = athleteInfo["id"] as? String,
                          let values = athlete["stats"] as? [String] else { continue }

                    let athleteName = (athleteInfo["displayName"] as? String)
                        ?? (athleteInfo["shortName"] as? String)
                        ?? "Player \(athleteID)"

                    if accumulated[athleteID] == nil {
                        accumulated[athleteID] = AccumulatedStats(name: athleteName, team: blockTeam)
                    }

                    func intStat(_ key: String) -> Int {
                        guard let idx = labelIndex[key], idx < values.count else { return 0 }
                        return Int(Double(values[idx]) ?? 0)
                    }

                    func parseSlashStat(_ key: String) -> (Int, Int) {
                        guard let idx = labelIndex[key], idx < values.count else { return (0, 0) }
                        let parts = values[idx].split(separator: "/")
                        let a = parts.count >= 1 ? Int(parts[0]) ?? 0 : 0
                        let b = parts.count >= 2 ? Int(parts[1]) ?? 0 : 0
                        return (a, b)
                    }

                    switch category {
                    case "passing":
                        let (comp, att) = parseSlashStat("C/ATT")
                        accumulated[athleteID]?.completions += comp
                        accumulated[athleteID]?.passAttempts += att
                        accumulated[athleteID]?.passYards += intStat("YDS")
                        accumulated[athleteID]?.passTDs += intStat("TD")
                        accumulated[athleteID]?.interceptions += intStat("INT")

                    case "rushing":
                        accumulated[athleteID]?.carries += intStat("CAR")
                        accumulated[athleteID]?.rushYards += intStat("YDS")
                        accumulated[athleteID]?.rushTDs += intStat("TD")
                        accumulated[athleteID]?.fumblesLost += intStat("FUM")

                    case "receiving":
                        accumulated[athleteID]?.receptions += intStat("REC")
                        accumulated[athleteID]?.recYards += intStat("YDS")
                        accumulated[athleteID]?.recTDs += intStat("TD")
                        accumulated[athleteID]?.targets += intStat("TAR")

                    case "kicking":
                        if let kicks = DFSFootballKicking.line(category: statCategory, athlete: athlete, team: blockTeam) {
                            accumulated[athleteID]?.fgMade += kicks.made
                            accumulated[athleteID]?.fgAttempted += kicks.attempted
                            accumulated[athleteID]?.patMade += kicks.extraPoints
                            accumulated[athleteID]?.patAttempted += kicks.extraPointAttempts
                        }

                    case "kickreturns", "puntreturns", "kickReturns", "puntReturns":
                        // DK: kick / punt return TD = 6. Vernell Brown's two
                        // return scores (Sep 12 2026) went unscored.
                        accumulated[athleteID]?.returnTDs += intStat("TD")

                    default:
                        break
                    }
                }
            }
        }

        // Calculate fantasy points and build results
        var results: [(String, Double, DFSPlayerLiveStats)] = []

        let conversions = DFSFootballConversions.counts(in: payload)
        for (athleteID, stats) in accumulated {
            let twoPointCount = conversions[athleteID] ?? 0
            let kickDistances = DFSFootballKicking.distances(payload: payload, name: stats.name,
                                                           team: stats.team, made: stats.fgMade)
            // DraftKings College Football Scoring
            let fantasyPoints =
                Double(stats.passYards) * 0.04 +
                Double(stats.passTDs) * 4.0 -
                Double(stats.interceptions) * 1.0 +
                Double(stats.rushYards) * 0.1 +
                Double(stats.rushTDs) * 6.0 +
                Double(stats.receptions) * 1.0 +
                Double(stats.recYards) * 0.1 +
                Double(stats.recTDs) * 6.0 -
                Double(stats.fumblesLost) * 1.0 +
                Double(stats.fgMade) * 3.0 +
                Double(stats.patMade) * 1.0 +
                Double(kickDistances?.bonus ?? 0) +
                Double(stats.returnTDs) * 6.0 +
                Double(twoPointCount) * 2.0 +
                // DK yardage bonuses: 300+ pass, 100+ rush, 100+ rec = +3 each
                (stats.passYards >= 300 ? 3.0 : 0) +
                (stats.rushYards >= 100 ? 3.0 : 0) +
                (stats.recYards >= 100 ? 3.0 : 0)

            let roundedPts = (fantasyPoints * 10).rounded() / 10

            let playerID = "cfb-\(athleteID)"

            // Map college football stats to DFSPlayerLiveStats fields:
            // points -> passYards (int, scaled)
            // rebounds -> rushYards (int)
            // assists -> receptions (int)
            // steals -> passTDs (int)
            // blocks -> rushTDs (int)
            // turnovers -> interceptions + fumbles lost (int)
            // minutes -> game status string
            // fgm/fga -> completions/attempts
            // threePM/threePA -> receiving TDs / targets
            // ftm/fta -> field goals made/attempted
            var liveStats = DFSPlayerLiveStats(
                extraStats: {
                    // INT/FUML split so the UI can show "1 INT" instead of
                    // the ambiguous combined "1 TO".
                    var ex: [String: Int] = [:]
                    if twoPointCount > 0 { ex["2PT"] = twoPointCount }
                    if stats.interceptions > 0 { ex["INT"] = stats.interceptions }
                    if stats.fumblesLost > 0 { ex["FUML"] = stats.fumblesLost }
                    // Carries: a back's volume is the read that yardage alone
                    // hides (14 carries for 40 yds vs 4 for 40).
                    if stats.carries > 0 { ex["CAR"] = stats.carries }
                    if stats.returnTDs > 0 { ex["RETTD"] = stats.returnTDs }
                    if stats.fgMade > 0 || stats.fgAttempted > 0 { ex["FGM"] = stats.fgMade; ex["FGA"] = stats.fgAttempted }
                    if stats.patMade > 0 || stats.patAttempted > 0 { ex["XPM"] = stats.patMade; ex["XPA"] = stats.patAttempted }
                    if stats.fgMade > 0, let kickDistances {
                        ex["FG40"] = kickDistances.mid; ex["FG50"] = kickDistances.long
                    }
                    return ex.isEmpty ? nil : ex
                }(),
                name: stats.name,
                points: stats.passYards,
                rebounds: stats.rushYards,
                assists: stats.receptions,
                steals: stats.passTDs,
                blocks: stats.rushTDs,
                turnovers: stats.interceptions + stats.fumblesLost,
                minutes: gameStatus,
                fgm: stats.completions, fga: stats.passAttempts,
                threePM: stats.recTDs, threePA: stats.targets,
                ftm: stats.fgMade,
                fta: stats.recYards,   // REC YARDS; kicker attempts use extraStats["FGA"].
                fantasyPoints: roundedPts,
                gameStatus: gameStatus,
                gameFinal: gameFinal
            )

            liveStats.team = stats.team.isEmpty ? nil : stats.team
            results.append((playerID, roundedPts, liveStats))
        }

        return results
    }

    static func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

// MARK: - NCAAFB ESPN Codable Models

struct NCAAFBScoreboardResponse: Codable, Sendable {
    let events: [NCAAFBScoreboardEvent]
}

struct NCAAFBScoreboardEvent: Codable, Sendable {
    let id: String
    let name: String?
    let date: Date
    let competitions: [NCAAFBScoreboardCompetition]
}

struct NCAAFBScoreboardCompetition: Codable, Sendable {
    let id: String
    let date: Date
    let competitors: [NCAAFBScoreboardCompetitor]
    let status: NCAAFBCompetitionStatus
}

struct NCAAFBScoreboardCompetitor: Codable, Sendable {
    let id: String
    let homeAway: String?
    let team: NCAAFBTeamRef
    let score: String?
}

struct NCAAFBTeamRef: Codable, Sendable {
    let id: String
    let abbreviation: String
    let displayName: String?
    let shortDisplayName: String?
}

struct NCAAFBCompetitionStatus: Codable, Sendable {
    let clock: Double?
    let displayClock: String?
    let period: Int?
    let type: NCAAFBStatusType
}

struct NCAAFBStatusType: Codable, Sendable {
    let id: String?
    let name: String?
    let state: String
    let completed: Bool?
}

struct NCAAFBRosterResponse: Codable, Sendable {
    let athletes: [NCAAFBRosterAthleteGroup]?
}

struct NCAAFBRosterAthleteGroup: Codable, Sendable {
    let position: String?
    let items: [NCAAFBRosterAthlete]?
}

struct NCAAFBRosterAthlete: Codable, Sendable {
    let id: String
    let fullName: String?
    let displayName: String?
    let shortName: String?
    let position: NCAAFBRosterPosition?
    let injuries: [NCAAFBRosterInjury]?
}

struct NCAAFBRosterPosition: Codable, Sendable {
    let abbreviation: String?
}

struct NCAAFBRosterInjury: Codable, Sendable {
    let status: String?
}
