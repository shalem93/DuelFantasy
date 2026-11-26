import Foundation

/// NFL classic prices belong to one DraftKings slate, not to the aggregate
/// player feed (which can mix main, afternoon, primetime and showdown).
nonisolated enum NFLClassicPricing {
    static func mainGames(in games: [DFSSlateGame], excluding excluded: Set<String> = []) -> [DFSSlateGame] {
        let current = games.filter { !excluded.contains($0.id) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let daytime = current.filter {
            let parts = calendar.dateComponents([.hour, .minute], from: $0.startTime)
            let hour = Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
            return hour >= 12 && hour < 18.5
        }
        return daytime.count >= 2 ? daytime : current
    }

    /// Prefer the familiar daytime scope. Holiday classics can also include
    /// primetime, but only an exact posted board may enable that full-day scope.
    static func mainGameCandidates(in games: [DFSSlateGame], excluding excluded: Set<String> = []) -> [[DFSSlateGame]] {
        let current = games.filter { !excluded.contains($0.id) }
        guard current.count >= 2 else { return [] }
        let preferred = mainGames(in: current)
        return Set(preferred.map(\.id)) == Set(current.map(\.id)) ? [current] : [preferred, current]
    }

    static func mainScope(in games: [DFSSlateGame], matching published: [(away: String, home: String, start: Date?)]) -> [DFSSlateGame]? {
        mainGameCandidates(in: games).first { matches(published, games: $0) }
    }

    private static func teamKey(_ team: String) -> String {
        switch team.uppercased() {
        case "WAS", "WSH": return "WSH"
        case "JAC", "JAX": return "JAX"
        case "LA", "LAR": return "LAR"
        default: return team.uppercased()
        }
    }

    static func matches(_ slateGames: [(away: String, home: String, start: Date?)], games: [DFSSlateGame]) -> Bool {
        guard games.count >= 2, slateGames.count == games.count else { return false }
        return games.allSatisfy { game in
            slateGames.contains {
                guard let start = $0.start else { return false }
                return teamKey($0.away) == teamKey(game.awayTeam)
                    && teamKey($0.home) == teamKey(game.homeTeam)
                    && abs(start.timeIntervalSince(game.startTime)) < 60
            }
        }
    }

    /// Exact full names (including suffix variants) only. A different player
    /// with the same first initial and surname must not donate their price.
    static func pricedPlayers(_ players: [DFSPlayer], salaries: [String: Int]) -> [DFSPlayer] {
        var byName: [String: Set<Int>] = [:]
        for (name, salary) in salaries where salary > 0 {
            let key = RotoGrindersSalaryProvider.stripNameSuffix(RotoGrindersSalaryProvider.normalizeName(name))
            byName[key, default: []].insert(salary)
        }
        return players.compactMap { player in
            let key = RotoGrindersSalaryProvider.stripNameSuffix(RotoGrindersSalaryProvider.normalizeName(player.name))
            let nickname = player.name.split(separator: " ").last.map { RotoGrindersSalaryProvider.normalizeName(String($0)) }
            let prices = byName[key] ?? (player.position == "DST" ? nickname.flatMap { byName[$0] } : nil)
            guard let prices, prices.count == 1, let salary = prices.first else { return nil }
            return DFSPlayer(id: player.id, name: player.name, team: player.team, position: player.position,
                             salary: salary, projectedPoints: player.projectedPoints, gameID: player.gameID,
                             injuryStatus: player.injuryStatus, battingOrder: player.battingOrder,
                             isConfirmedActive: player.isConfirmedActive, gamesPlayed: player.gamesPlayed,
                             playedRecently: player.playedRecently, isStartingGoalie: player.isStartingGoalie,
                             nflDepthRank: player.nflDepthRank)
        }
    }
}
