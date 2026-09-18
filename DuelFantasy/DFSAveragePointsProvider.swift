import Foundation

/// The builder's AVG is DraftKings' published FPPG, never a projection or
/// a salary-derived estimate. Keep it separate from bot projections.
actor DFSAveragePointsProvider {
    static let shared = DFSAveragePointsProvider()
    private let session: URLSession
    private var indexCache: (Date, Index)?
    private var poolCache: [Int: (Date, Pool)] = [:]
    private let lifetime: TimeInterval = 600

    init(session: URLSession = .shared) { self.session = session }

    func averages(sport: String, players: [DFSPlayer], games: [DFSSlateGame]) async -> [String: Double] {
        guard !players.isEmpty, !games.isEmpty else { return [:] }
        guard let index = await index() else { return [:] }
        let candidates = index.candidates(sport: sport, games: games)
        var result: [String: Double] = [:]
        var coveredGames = Set<Int>()
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            let gameIDs = Set(candidate.games.map(\.gameId))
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

    /// DK's injury/availability flag per player, mapped to the app's codes
    /// ("O", "IR", "D", "Q"). DK marks scratches on its board before lock —
    /// ESPN and the salary feed carried nothing for two healthy-scratch
    /// starters owned at 53% and 82% (SYR @ PITT, Sep 17 2026).
    func statuses(sport: String, players: [DFSPlayer], games: [DFSSlateGame]) async -> [String: String] {
        guard !players.isEmpty, !games.isEmpty else { return [:] }
        guard let index = await index() else { return [:] }
        let candidates = index.candidates(sport: sport, games: games)
        var result: [String: String] = [:]
        var coveredGames = Set<Int>()
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            let gameIDs = Set(candidate.games.map(\.gameId))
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
