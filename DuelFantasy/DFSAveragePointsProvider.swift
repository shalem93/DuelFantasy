import Foundation

/// Basketball AVG uses this season's completed ESPN game logs. Other sports
/// use DK's published FPPG. Never display bot projections or salary estimates.
actor DFSAveragePointsProvider {
    static let shared = DFSAveragePointsProvider()
    private let session: URLSession
    private var indexCache: (Date, Index)?
    private var poolCache: [Int: (Date, Pool)] = [:]
    private var masterCache: [String: (Date, [Int: StartedGroup])] = [:]
    private let lifetime: TimeInterval = 600
    private var seasonCache: [String: (at: Date, average: Double?)] = [:]
    private var seasonTasks: [String: Task<Double?, Never>] = [:]

    init(session: URLSession = .shared) { self.session = session }

    func averages(sport: String, players: [DFSPlayer], games: [DFSSlateGame], now: Date = Date()) async -> [String: Double] {
        guard !players.isEmpty, !games.isEmpty else { return [:] }
        if DFSBasketballSeason.sports.contains(sport) {
            return await basketballAverages(sport: sport, players: players, now: now)
        }
        let candidates = await candidateGroups(sport: sport, games: games)
        var result: [String: Double] = [:]
        var coveredGames = Set<Int>()
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            let gameIDs = candidate.gameIDs
            // Classic and showdown pools often repeat the same games. One
            // successful pool covers them; don't fetch one per player/row.
            guard !gameIDs.isSubset(of: coveredGames) else { continue }
            guard let pool = await pool(id: candidate.draftGroupId),
                  pool.draftStats.contains(where: { $0.abbr.uppercased() == "FPPG" }) else { continue }
            let values = pool.averages(for: players, games: games, sport: sport)
            result.merge(values, uniquingKeysWith: { first, _ in first })
            coveredGames.formUnion(gameIDs)
        }
        return result
    }

    private func basketballAverages(sport: String, players: [DFSPlayer], now: Date) async -> [String: Double] {
        let season = DFSBasketballSeason.year(sport: sport, at: now)
        var result: [String: Double] = [:]
        // Bounded fan-out for large classic pools; showdown shares the same
        // season/player cache and pending requests, never one request per row.
        for offset in stride(from: 0, to: players.count, by: 8) {
            if Task.isCancelled { break }
            let batch = Array(players[offset..<min(offset + 8, players.count)])
            await withTaskGroup(of: (String, Double?).self) { group in
                for player in batch {
                    group.addTask { (player.id, await self.basketballAverage(player: player, sport: sport, season: season, now: now)) }
                }
                for await (id, average) in group { if let average { result[id] = average } }
            }
        }
        return result
    }

    private func basketballAverage(player: DFSPlayer, sport: String, season: Int, now: Date) async -> Double? {
        guard player.id.hasPrefix(sport.lowercased() + "-") else { return nil }
        let key = "\(sport)|\(season)|\(player.id)"
        if let hit = seasonCache[key], Date().timeIntervalSince(hit.at) < lifetime { return hit.average }
        if let task = seasonTasks[key] { return await task.value }
        let provider = ESPNPlayerGameLogProvider(session: session)
        let task = Task { try? await provider.fetchBasketballSeasonAverage(playerID: player.id, season: season, now: now) }
        seasonTasks[key] = task
        let average = await task.value
        seasonTasks[key] = nil
        seasonCache = seasonCache.filter { Date().timeIntervalSince($0.value.at) < lifetime }
        seasonCache[key] = (Date(), average)
        return average
    }

    /// DK's injury/availability flag per player, mapped to the app's codes
    /// ("O", "IR", "D", "Q"). DK marks scratches on its board before lock —
    /// ESPN and the salary feed carried nothing for two healthy-scratch
    /// starters owned at 53% and 82% (SYR @ PITT, Sep 17 2026).
    func statuses(sport: String, players: [DFSPlayer], games: [DFSSlateGame]) async -> [String: String] {
        guard !players.isEmpty, !games.isEmpty else { return [:] }
        let candidates = await candidateGroups(sport: sport, games: games)
        var result: [String: String] = [:]
        var coveredGames = Set<Int>()
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            let gameIDs = candidate.gameIDs
            guard !gameIDs.isSubset(of: coveredGames) else { continue }
            guard let pool = await pool(id: candidate.draftGroupId) else { continue }
            let values = pool.statuses(for: players, games: games, sport: sport)
            result.merge(values, uniquingKeysWith: { first, _ in first })
            coveredGames.formUnion(gameIDs)
        }
        return result
    }

    nonisolated static func appStatus(fromDK raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces).uppercased(), !raw.isEmpty, raw != "NONE" else { return nil }
        switch raw {
        case "OUT", "O", "SUSP", "SUSPENDED", "NA": return "O"
        case "IR", "PUP", "NFI": return "IR"
        case "D", "DOUBTFUL": return "D"
        case "Q", "QUESTIONABLE", "GTD", "DTD": return "Q"
        default: return nil
        }
    }

    /// Draft groups covering the slate, best first: DK's index, then any
    /// started group it no longer lists. The index only carries groups that
    /// haven't locked, and football fields generate AT lock — often on a
    /// device that loaded the slate after kickoff. CFB's 3:30 Afternoon
    /// group (155461) had dropped out of it, so LJ Martin, Ryan Coleman-
    /// Williams and Nico Iamaleava, all OUT on DK's board, went into bot
    /// lineups (Oct 24 2026). LineupHQ's day file still lists started
    /// groups with DK's competition ids, and DK still serves their boards.
    private func candidateGroups(sport: String, games: [DFSSlateGame]) async -> [Candidate] {
        let index = await index()
        var result = (index?.candidates(sport: sport, games: games) ?? []).map {
            Candidate(draftGroupId: $0.draftGroupId, gameIDs: Set($0.games.map(\.gameId)))
        }
        guard !["PGA", "UFC", "NASCAR"].contains(sport) else { return result }
        let known = Set(result.map(\.draftGroupId))
        let started = await startedGroups(sport: sport, games: games).filter { !known.contains($0.draftGroupId) }
        result += started
            .sorted {
                if $0.isClassic != $1.isClassic { return $0.isClassic }
                if $0.gameIDs.count != $1.gameIDs.count { return $0.gameIDs.count > $1.gameIDs.count }
                return $0.draftGroupId < $1.draftGroupId
            }
            .map { Candidate(draftGroupId: $0.draftGroupId, gameIDs: $0.gameIDs) }
        return result
    }

    private func startedGroups(sport: String, games: [DFSSlateGame]) async -> [StartedGroup] {
        let path: String
        switch sport {
        case "EPL", "UCL", "WC": path = "soc"
        case "WNBA": path = "nba"
        case "NCAAM": path = "ncaab"
        default: path = sport.lowercased()
        }
        let days = Set(games.map { Self.day($0.startTime) })
        var groups: [StartedGroup] = []
        for day in days.sorted() {
            for group in await master(path: path, day: day).values {
                let covers = group.starts.contains { start in
                    games.contains { abs(start.timeIntervalSince($0.startTime)) < 600 }
                }
                if covers { groups.append(group) }
            }
        }
        return groups
    }

    /// LineupHQ's DK slates for one ET day ("yyyyMMdd"), keyed by draft group id.
    private func master(path: String, day: String) async -> [Int: StartedGroup] {
        let key = "\(path)|\(day)"
        if let (date, value) = masterCache[key], Date().timeIntervalSince(date) < lifetime { return value }
        guard day.count == 8 else { return [:] }
        let y = day.prefix(4), m = day.dropFirst(4).prefix(2), d = day.suffix(2)
        guard let file: MasterFile = await fetch("https://s3.amazonaws.com/json.rotogrinders.com/v2.00/\(y)/\(m)/\(d)/slates/\(path)-master.json") else { return [:] }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var value: [Int: StartedGroup] = [:]
        for (id, entry) in file.draftkings ?? [:] {
            guard let groupID = Int(id), let type = entry.type?.lowercased(),
                  type == "classic" || type == "showdown" else { continue }
            let rows = entry.games ?? []
            let gameIDs = Set(rows.compactMap { $0.scheduleId.flatMap { Int($0) } })
            let starts = rows.compactMap { $0.date.flatMap(format.date(from:)) }
            guard !gameIDs.isEmpty, !starts.isEmpty else { continue }
            value[groupID] = StartedGroup(draftGroupId: groupID, gameIDs: gameIDs, starts: starts, isClassic: type == "classic")
        }
        masterCache[key] = (Date(), value)
        return value
    }

    private func index() async -> Index? {
        if let (date, value) = indexCache, Date().timeIntervalSince(date) < lifetime { return value }
        guard let value: Index = await fetch("https://api.draftkings.com/draftgroups/v1/") else { return nil }
        indexCache = (Date(), value)
        return value
    }

    private func pool(id: Int) async -> Pool? {
        if let (date, value) = poolCache[id], Date().timeIntervalSince(date) < lifetime { return value }
        guard let value: Pool = await fetch("https://api.draftkings.com/draftgroups/v1/draftgroups/\(id)/draftables"),
              !value.draftables.isEmpty else { return nil }
        poolCache = poolCache.filter { Date().timeIntervalSince($0.value.0) < lifetime }
        poolCache[id] = (Date(), value)
        return value
    }

    private func fetch<T: Decodable>(_ address: String) async -> T? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    nonisolated struct Index: Decodable {
        let draftGroups: [Group]
        let gameTypes: [GameType]

        func candidates(sport: String, games: [DFSSlateGame]) -> [Group] {
            let code: String
            switch sport {
            case "EPL", "UCL", "WC": code = "SOC"
            case "UFC": code = "MMA"
            case "PGA": code = "GOLF"
            case "NASCAR": code = "NAS"
            case "WNBA": code = "NBA"
            case "NCAAM": code = "CBB"
            default: code = sport
            }
            let formats = Dictionary(gameTypes.map { ($0.gameTypeId, $0.name) }, uniquingKeysWith: { a, _ in a })
            let individualSport = ["PGA", "UFC", "NASCAR"].contains(sport)
            return draftGroups.filter { group in
                guard group.contestType.sport == code,
                      ["Classic", "Showdown", "Showdown Captain Mode"].contains(formats[group.gameTypeId] ?? ""),
                      group.games.contains(where: { game in
                          guard let start = DFSAveragePointsProvider.date(game.startDate) else { return false }
                          return games.contains {
                              individualSport
                                  ? DFSAveragePointsProvider.day(start) == DFSAveragePointsProvider.day($0.startTime)
                                  : abs(start.timeIntervalSince($0.startTime)) < 600
                          }
                      }) else { return false }
                let leagues = Set(group.leagues.map { $0.leagueAbbreviation.uppercased() })
                switch sport {
                case "EPL": return leagues == ["EPL"]
                case "UCL": return leagues == ["UCL"]
                case "WC": return leagues == ["WC"]
                case "WNBA": return leagues.contains("WNBA")
                case "NBA": return !leagues.contains("WNBA")
                default: return true
                }
            }.sorted {
                let aClassic = formats[$0.gameTypeId] == "Classic"
                let bClassic = formats[$1.gameTypeId] == "Classic"
                if aClassic != bClassic { return aClassic }
                if $0.games.count != $1.games.count { return $0.games.count > $1.games.count }
                return $0.draftGroupId < $1.draftGroupId
            }
        }
    }

    nonisolated struct Candidate { let draftGroupId: Int; let gameIDs: Set<Int> }
    nonisolated struct StartedGroup {
        let draftGroupId: Int
        let gameIDs: Set<Int>
        let starts: [Date]
        let isClassic: Bool
    }
    nonisolated struct MasterFile: Decodable { let draftkings: [String: MasterEntry]? }
    nonisolated struct MasterEntry: Decodable { let type: String?; let games: [MasterGame]? }
    /// `date` is UTC ("2026-10-24 19:30:00"); `scheduleId` is DK's competition id.
    nonisolated struct MasterGame: Decodable { let date: String?; let scheduleId: String? }

    nonisolated struct GameType: Decodable { let gameTypeId: Int; let name: String }
    nonisolated struct Group: Decodable {
        let draftGroupId: Int
        let gameTypeId: Int
        let contestType: ContestType
        let games: [Game]
        let leagues: [League]
    }
    nonisolated struct ContestType: Decodable { let sport: String }
    nonisolated struct League: Decodable { let leagueAbbreviation: String }
    nonisolated struct Game: Decodable { let gameId: Int; let startDate: String }

    nonisolated struct Pool: Decodable {
        let draftables: [Draftable]
        let draftStats: [StatDefinition]

        func statuses(for players: [DFSPlayer], games: [DFSSlateGame], sport: String) -> [String: String] {
            let byName = Dictionary(grouping: draftables, by: { DFSAveragePointsProvider.nameKey($0.displayName) })
            let byGame = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var result: [String: String] = [:]
            for player in players {
                let matches = matchedRows(for: player, byName: byName, byGame: byGame, sport: sport)
                guard Set(matches.map(\.playerId)).count == 1,
                      let status = matches.compactMap({ DFSAveragePointsProvider.appStatus(fromDK: $0.status) }).first else { continue }
                result[player.id] = status
            }
            return result
        }

        private func matchedRows(for player: DFSPlayer, byName: [String: [Draftable]], byGame: [String: DFSSlateGame], sport: String) -> [Draftable] {
            let name = DFSAveragePointsProvider.nameKey(player.name)
            let nickname = player.name.split(separator: " ").last.map { DFSAveragePointsProvider.nameKey(String($0)) }
            let rows = byName[name] ?? (player.position == "DST" ? nickname.flatMap { byName[$0] } : nil) ?? []
            let teamSport = !["PGA", "UFC", "NASCAR"].contains(sport)
            func candidateRows(requireTeam: Bool) -> [Draftable] {
                rows.filter { row in
                    guard DFSAveragePointsProvider.positionsMatch(player.position, row.position, sport: sport) else { return false }
                    if teamSport, requireTeam {
                        guard let team = row.teamAbbreviation,
                              DFSAveragePointsProvider.teamKey(team) == DFSAveragePointsProvider.teamKey(player.team) else { return false }
                    }
                    guard let gameID = player.gameID, let game = byGame[gameID],
                          let start = row.competition?.startTime.flatMap(DFSAveragePointsProvider.date) else { return false }
                    return teamSport
                        ? abs(start.timeIntervalSince(game.startTime)) < 600
                        : DFSAveragePointsProvider.day(start) == DFSAveragePointsProvider.day(game.startTime)
                }
            }
            var matches = candidateRows(requireTeam: true)
            if matches.isEmpty, teamSport { matches = candidateRows(requireTeam: false) }
            return matches
        }

        func averages(for players: [DFSPlayer], games: [DFSSlateGame], sport: String) -> [String: Double] {
            // The numeric ID differs by sport (soccer 745, NFL 90). Read
            // the definition, so opponent rank or projections can't leak in.
            guard let statID = draftStats.first(where: { $0.abbr.uppercased() == "FPPG" })?.id else { return [:] }
            let byName = Dictionary(grouping: draftables, by: { DFSAveragePointsProvider.nameKey($0.displayName) })
            let byGame = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var result: [String: Double] = [:]
            for player in players {
                let name = DFSAveragePointsProvider.nameKey(player.name)
                let nickname = player.name.split(separator: " ").last.map { DFSAveragePointsProvider.nameKey(String($0)) }
                let rows = byName[name] ?? (player.position == "DST" ? nickname.flatMap { byName[$0] } : nil) ?? []
                let teamSport = !["PGA", "UFC", "NASCAR"].contains(sport)
                func candidateRows(requireTeam: Bool) -> [Draftable] {
                    rows.filter { row in
                        guard DFSAveragePointsProvider.positionsMatch(player.position, row.position, sport: sport) else { return false }
                        if teamSport, requireTeam {
                            guard let team = row.teamAbbreviation,
                                  DFSAveragePointsProvider.teamKey(team) == DFSAveragePointsProvider.teamKey(player.team) else { return false }
                        }
                        guard let gameID = player.gameID, let game = byGame[gameID],
                              let start = row.competition?.startTime.flatMap(DFSAveragePointsProvider.date) else { return false }
                        // A player on tomorrow's slate must not inherit a stale
                        // value from a different date/competition's pool.
                        return teamSport
                            ? abs(start.timeIntervalSince(game.startTime)) < 600
                            : DFSAveragePointsProvider.day(start) == DFSAveragePointsProvider.day(game.startTime)
                    }
                }
                // DK and ESPN disagree on plenty of college abbreviations
                // (BAMA/ALA, IL/ILL, TEMP/TEM …) — Ryan Coleman-Williams showed
                // "— AVG" at $7,900 with a 21.9 FPPG row sitting right there.
                // The team check only disambiguates same-name players inside
                // one game, so when it finds nothing fall back to name +
                // position + kickoff; the single-identity guard below still
                // rejects any genuinely ambiguous match.
                var matches = candidateRows(requireTeam: true)
                if matches.isEmpty, teamSport { matches = candidateRows(requireTeam: false) }
                let identities = Set(matches.map(\.playerId))
                let values = Set(matches.compactMap { row in
                    row.draftStatAttributes.first(where: { $0.id == statID })?.number
                })
                // Collapse FLEX/CPT duplicate rows, but reject ambiguous
                // identities or conflicting values. A real zero is valid.
                if identities.count == 1, values.count == 1 { result[player.id] = values.first }
            }
            return result
        }
    }

    nonisolated struct StatDefinition: Decodable { let id: Int; let abbr: String }
    nonisolated struct Draftable: Decodable {
        let playerId: Int
        let displayName: String
        let position: String
        let teamAbbreviation: String?
        let competition: Competition?
        let draftStatAttributes: [StatValue]
        /// DK's board status: "OUT", "IR", "Q", "D", "SUSP", or nil/"None".
        let status: String?
    }
    nonisolated struct Competition: Decodable { let startTime: String? }
    nonisolated struct StatValue: Decodable {
        let id: Int
        let number: Double?
        private enum CodingKeys: String, CodingKey { case id, value }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            let value = (try? c.decode(Double.self, forKey: .value))
                ?? (try? c.decode(String.self, forKey: .value)).flatMap(Double.init)
            number = value.flatMap { $0.isFinite ? $0 : nil }
        }
    }

    nonisolated private static func nameKey(_ name: String) -> String {
        RotoGrindersSalaryProvider.stripNameSuffix(RotoGrindersSalaryProvider.normalizeName(name))
    }

    nonisolated private static func teamKey(_ team: String) -> String {
        switch team.uppercased() {
        case "WAS", "WSH": return "WSH"
        case "JAC", "JAX": return "JAX"
        case "LA", "LAR": return "LAR"
        case "ATH", "OAK": return "ATH"
        case "NY", "NYK": return "NYK"
        case "GS", "GSW": return "GSW"
        case "SA", "SAS": return "SAS"
        case "NO", "NOP": return "NOP"
        case "UTAH", "UTA": return "UTA"
        case "MU", "MUN": return "MUN"
        default: return team.uppercased()
        }
    }

    nonisolated private static func positionsMatch(_ ours: String, _ theirs: String, sport: String) -> Bool {
        if ["PGA", "UFC", "NASCAR"].contains(sport) { return true }
        func key(_ value: String) -> String {
            if ["EPL", "UCL", "WC"].contains(sport) {
                return ["GK": "GK", "G": "GK", "DEF": "D", "MID": "M", "FWD": "F"][value] ?? value
            }
            if sport == "MLB", ["SP", "RP", "P"].contains(value) { return "P" }
            if sport == "NHL", ["LW", "RW", "W"].contains(value) { return "W" }
            return value
        }
        return theirs.split(separator: "/").contains { key(String($0)) == key(ours) }
    }

    nonisolated private static func date(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = format.date(from: text) { return value }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: text)
    }

    nonisolated private static func day(_ date: Date) -> String {
        RotoGrindersSalaryProvider.dateKeyStatic(for: date)
    }
}
