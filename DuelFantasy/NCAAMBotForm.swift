import Foundation

nonisolated struct DFSBasketballSeasonForm: Sendable, Equatable {
    let games: Int
    let average: Double
    let minutes: Double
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
    private var cache: [String: (at: Date, form: NCAAMBotForm?)] = [:]
    private var pending: [String: Task<NCAAMBotForm?, Never>] = [:]
    init(session: URLSession = .shared) { provider = ESPNPlayerGameLogProvider(session: session) }

    func forms(players: [DFSPlayer], games: [DFSSlateGame], now: Date = Date()) async -> [String: NCAAMBotForm] {
        let gameMap = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let candidates = players.filter { $0.id.hasPrefix("ncaam-") && gameMap[$0.gameID ?? ""] != nil }
        var result: [String: NCAAMBotForm] = [:]
        for offset in stride(from: 0, to: candidates.count, by: 8) {
            if Task.isCancelled { break }
            let batch = candidates[offset..<min(offset + 8, candidates.count)]
            await withTaskGroup(of: (String, NCAAMBotForm?).self) { group in
                for player in batch {
                    let game = gameMap[player.gameID!]!
                    group.addTask { (player.id, await self.form(player: player, game: game, now: now)) }
                }
                for await (id, form) in group { if let form { result[id] = form } }
            }
        }
        return result
    }

    private func form(player: DFSPlayer, game: DFSSlateGame, now: Date) async -> NCAAMBotForm? {
        let season = DFSBasketballSeason.year(sport: "NCAAM", at: game.startTime)
        let cutoff = min(now, game.startTime.addingTimeInterval(-0.001))
        let key = "\(player.id)|\(game.id)|\(game.startTime.timeIntervalSince1970)|\(season)"
        let old = cache[key]
        if let old, Date().timeIntervalSince(old.at) < 600, old.form.map({ $0.asOf <= cutoff }) ?? true { return old.form }
        if let task = pending[key] { return await task.value }
        let provider = provider
        let task = Task<NCAAMBotForm?, Never> {
            guard let value = try? await provider.fetchBasketballSeasonForm(playerID: player.id, season: season, now: cutoff, excludingEventID: game.id) else { return nil }
            return .init(gameID: game.id, season: season, asOf: cutoff, production: value)
        }
        pending[key] = task
        let value = await task.value ?? old?.form
        pending[key] = nil
        cache = cache.filter { Date().timeIntervalSince($0.value.at) < 86400 }
        cache[key] = (Date(), value)
        return value
    }
}
