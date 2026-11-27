import Foundation

nonisolated struct DFSBasketballSeasonForm: Sendable, Equatable {
    let games: Int
    let average: Double
    let minutes: Double
    var playedEvents: [String: Date] = [:]
    var isRotation: Bool { games > 0 && minutes >= 10 && average >= 5 }

    /// A first appearance is meaningful, but is not a full-season projection.
    /// Share this blend with the pregame worker; never use tonight's live FPTS.
    func estimate(baseline: Double) -> Double {
        let confidence = min(0.9, 0.6 + Double(min(games, 3)) * 0.1)
        return max(0, average * confidence + max(0, baseline) * (1 - confidence))
    }
}

nonisolated struct NCAAMBotForm: Sendable, Equatable {
    let gameID: String
    let season: Int
    let asOf: Date
    let production: DFSBasketballSeasonForm
    var recentTeamGames: [String]? = nil

    var missedRecentGames: Int {
        var missed = 0
        for id in recentTeamGames ?? [] {
            if production.playedEvents[id] != nil { break }
            missed += 1
        }
        return missed
    }

    func valid(for player: DFSPlayer, games: [DFSSlateGame], now: Date) -> Bool {
        gameID == player.gameID && asOf <= now && games.contains {
            $0.id == gameID && asOf < $0.startTime && season == DFSBasketballSeason.year(sport: "NCAAM", at: $0.startTime)
        }
    }

    static func confirmedReturn(_ player: DFSPlayer, form: Self, games: [DFSSlateGame], signals: [String: DFSPregameSignal], now: Date) -> Bool {
        guard let signal = signals[player.id], signal.gameID == form.gameID, signal.starter, !signal.out,
              let game = games.first(where: { $0.id == form.gameID }), signal.observedAt <= now,
              signal.observedAt < game.startTime, game.startTime.timeIntervalSince(signal.observedAt) <= 6 * 3600 else { return false }
        return true
    }

    /// Filter before every generator path, including emergency fills. A salary
    /// listing or old good game cannot make two consecutive absences eligible.
    static func eligible(_ players: [DFSPlayer], forms: [String: Self], games: [DFSSlateGame], signals: [String: DFSPregameSignal], now: Date = Date()) -> [DFSPlayer] {
        players.filter { player in
            guard let form = forms[player.id], form.valid(for: player, games: games, now: now), form.missedRecentGames >= 2 else { return true }
            return confirmedReturn(player, form: form, games: games, signals: signals, now: now)
                && !["O", "D", "IR", "IL"].contains((player.injuryStatus ?? "").uppercased())
        }
    }

    static func applying(to players: [DFSPlayer], baseline: [DFSPlayer], forms: [String: Self],
                         games: [DFSSlateGame], signals: [String: DFSPregameSignal], now: Date = Date()) -> [DFSPlayer] {
        let originals = Dictionary(baseline.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return players.map { player in
            guard let form = forms[player.id], let original = originals[player.id],
                  form.gameID == player.gameID, let game = games.first(where: { $0.id == form.gameID }),
                  form.season == DFSBasketballSeason.year(sport: "NCAAM", at: game.startTime),
                  form.asOf < game.startTime, form.asOf <= now, form.production.games > 0,
                  !["O", "D", "IR", "IL"].contains(player.injuryStatus ?? "") else { return player }
            var estimate = form.production.estimate(baseline: original.projectedPoints)
            if form.missedRecentGames > 0 && !confirmedReturn(player, form: form, games: games, signals: signals, now: now) { estimate *= 0.5 }
            // Availability has already been validated by DFSPregameProjection.
            if let signal = signals[player.id], signal.gameID == form.gameID,
               signal.observedAt < game.startTime, signal.observedAt <= now,
               game.startTime.timeIntervalSince(signal.observedAt) <= 6 * 3600 {
                if signal.out { return player }
                if signal.starter { estimate = max(estimate, 20) }
            }
            var result = DFSPlayer(id: player.id, name: player.name, team: player.team, position: player.position,
                salary: player.salary, projectedPoints: estimate, gameID: player.gameID, injuryStatus: player.injuryStatus,
                battingOrder: player.battingOrder, isConfirmedActive: player.isConfirmedActive, gamesPlayed: player.gamesPlayed)
            result.playedRecently = player.playedRecently
            result.isStartingGoalie = player.isStartingGoalie
            result.nflDepthRank = player.nflDepthRank
            return result
        }
    }
}

actor NCAAMBotFormProvider {
    static let shared = NCAAMBotFormProvider()
    private let provider: ESPNPlayerGameLogProvider
    private let session: URLSession
    private var teamContexts: [String: (at: Date, cutoff: Date, teams: [String: [String]])] = [:]
    private var pendingContexts: [String: Task<[String: [String]], Never>] = [:]
    private var cache: [String: (at: Date, form: NCAAMBotForm?)] = [:]
    private var pending: [String: Task<NCAAMBotForm?, Never>] = [:]
    init(session: URLSession = .shared) { self.session = session; provider = ESPNPlayerGameLogProvider(session: session) }

    func forms(players: [DFSPlayer], games: [DFSSlateGame], now: Date = Date()) async -> [String: NCAAMBotForm] {
        let gameMap = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let candidates = players.filter { $0.id.hasPrefix("ncaam-") && gameMap[$0.gameID ?? ""] != nil }
        guard !candidates.isEmpty else { return [:] }
        var contexts: [String: [String: [String]]] = [:]
        let requested = Set(candidates.compactMap(\.gameID))
        let targets = Array(gameMap.values.filter { requested.contains($0.id) })
        for offset in stride(from: 0, to: targets.count, by: 4) {
            await withTaskGroup(of: (String, [String: [String]]).self) { group in
                for game in targets[offset..<min(offset + 4, targets.count)] {
                    group.addTask { (game.id, await self.context(for: game, now: now)) }
                }
                for await (id, teams) in group { contexts[id] = teams }
            }
        }
        var result: [String: NCAAMBotForm] = [:]
        for offset in stride(from: 0, to: candidates.count, by: 8) {
            if Task.isCancelled { break }
            let batch = candidates[offset..<min(offset + 8, candidates.count)]
            await withTaskGroup(of: (String, NCAAMBotForm?).self) { group in
                for player in batch {
                    let game = gameMap[player.gameID!]!
                    let recent = contexts[game.id]?[player.team]
                    group.addTask { (player.id, await self.form(player: player, game: game, recent: recent, now: now)) }
                }
                for await (id, form) in group { if let form { result[id] = form } }
            }
        }
        return result
    }

    private func form(player: DFSPlayer, game: DFSSlateGame, recent: [String]?, now: Date) async -> NCAAMBotForm? {
        let season = DFSBasketballSeason.year(sport: "NCAAM", at: game.startTime)
        let cutoff = min(now, game.startTime.addingTimeInterval(-0.001))
        let key = "\(player.id)|\(game.id)|\(game.startTime.timeIntervalSince1970)|\(season)"
        let old = cache[key]
        if let old, Date().timeIntervalSince(old.at) < 600, old.form.map({ $0.asOf <= cutoff }) ?? true { return old.form }
        if let task = pending[key] { return await task.value }
        let provider = provider
        let task = Task<NCAAMBotForm?, Never> {
            guard let value = try? await provider.fetchBasketballSeasonForm(playerID: player.id, season: season, now: cutoff, excludingEventID: game.id, includeEmpty: (recent?.count ?? 0) >= 2) else { return nil }
            return .init(gameID: game.id, season: season, asOf: cutoff, production: value,
                         recentTeamGames: recent ?? old?.form?.recentTeamGames)
        }
        pending[key] = task
        let value = await task.value ?? old?.form
        pending[key] = nil
        cache = cache.filter { Date().timeIntervalSince($0.value.at) < 86400 }
        cache[key] = (Date(), value)
        return value
    }
    private func context(for game: DFSSlateGame, now: Date) async -> [String: [String]] {
        let cutoff = min(now, game.startTime.addingTimeInterval(-0.001))
        let key = "\(game.id)|\(game.startTime.timeIntervalSince1970)"
        let old = teamContexts[key]
        if let old, Date().timeIntervalSince(old.at) < 600, old.cutoff <= cutoff { return old.teams }
        if let task = pendingContexts[key] { return await task.value }
        let session = session
        let task = Task<[String: [String]], Never> {
            guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/basketball/mens-college-basketball/summary?event=\(game.id)"),
                  let payload = await ESPNJSON.fetchObject(url, session: session),
                  let header = payload["header"] as? [String: Any], header["id"] as? String == game.id,
                  let competition = (header["competitions"] as? [[String: Any]])?.first,
                  let competitors = competition["competitors"] as? [[String: Any]] else { return [:] }
            let teams = competitors.compactMap { $0["team"] as? [String: Any] }
            guard Set(teams.compactMap { $0["abbreviation"] as? String }) == Set([game.awayTeam, game.homeTeam]) else { return [:] }
            let season = DFSBasketballSeason.year(sport: "NCAAM", at: game.startTime)
            var result: [String: [String]] = [:]
            for team in teams {
                guard let id = team["id"] as? String, let code = team["abbreviation"] as? String,
                      let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/basketball/mens-college-basketball/teams/\(id)/schedule?season=\(season)"),
                      let schedule = await ESPNJSON.fetchObject(url, session: session),
                      (schedule["season"] as? [String: Any])?["year"] as? Int == season,
                      (schedule["team"] as? [String: Any])?["id"] as? String == id,
                      let events = schedule["events"] as? [[String: Any]] else { continue }
                let completed: [(String, Date)] = events.compactMap { event in
                    guard let eid = event["id"] as? String, eid != game.id,
                          let raw = event["date"] as? String, let date = DFSSlateDateScope.parseInstant(raw), date < cutoff,
                          date >= DFSBasketballSeason.start(sport: "NCAAM", season: season),
                          let comp = (event["competitions"] as? [[String: Any]])?.first,
                          ((comp["status"] as? [String: Any])?["type"] as? [String: Any])?["state"] as? String == "post" else { return nil }
                    return (eid, date)
                }
                result[code] = Array(completed.sorted { $0.1 > $1.1 }.prefix(3).map { $0.0 })
            }
            return result
        }
        pendingContexts[key] = task
        let fresh = await task.value
        pendingContexts[key] = nil
        let value = fresh.isEmpty && (old?.cutoff ?? .distantFuture) <= cutoff ? (old?.teams ?? [:]) : fresh
        if !value.isEmpty { teamContexts[key] = (Date(), cutoff, value) }
        return value
    }

}
