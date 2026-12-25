import Foundation

/// Server estimates are distinct from a player's displayed FPPG and live score.
nonisolated struct DFSPregameSignal: Codable, Hashable, Sendable {
    let projection: Double
    let out: Bool
    let starter: Bool
    var roleKnown: Bool? = nil
    var nflDepthRank: Int? = nil
    var questionable: Bool? = nil
    var seasonRotation: Bool? = nil
    let battingOrder: Int?
    let observedAt: Date
    let gameID: String
    let sources: [String]
    enum CodingKeys: String, CodingKey {
        case projection, out, starter, sources, questionable
        case nflDepthRank = "nfl_depth_rank", roleKnown = "role_known", seasonRotation = "season_rotation"
        case battingOrder = "batting_order", observedAt = "observed_at", gameID = "game_id"
    }
}

nonisolated struct DFSPregameSnapshot: Decodable, Sendable {
    let revision: Int64
    let signals: [String: DFSPregameSignal]
}

nonisolated struct DFSPregameScope: Encodable, Sendable {
    struct Game: Encodable, Sendable {
        let id: String
        let start: Date
        let away: String
        let home: String
    }
    struct Player: Encodable, Sendable {
        let id, name, team, position: String
        let salary: Int
        let projection: Double
        let gameID: String
        let injury: String?
        let battingOrder: Int?
        let startingGoalie: Bool
        let nflDepthRank: Int?
        enum CodingKeys: String, CodingKey {
            case id, name, team, position, salary, projection, injury
            case gameID = "game_id", battingOrder = "batting_order", startingGoalie = "starting_goalie", nflDepthRank = "nfl_depth_rank"
        }
    }
    let tournamentID: String
    let sport: String
    let games: [Game]
    let players: [Player]
    let slots: [String]?
    let salaryCap: Int
    let isSingleGame: Bool
    enum CodingKeys: String, CodingKey {
        case sport, games, players, slots
        case tournamentID = "tournament_id", salaryCap = "salary_cap", isSingleGame = "is_single_game"
    }
}

nonisolated enum DFSPregameProjection {
    static func valid(_ signal: DFSPregameSignal, for player: DFSPlayer, start: Date, now: Date) -> Bool {
        signal.gameID == player.gameID && signal.observedAt < start && signal.observedAt <= now
            && start.timeIntervalSince(signal.observedAt) <= 6 * 3600
            && signal.projection.isFinite && signal.projection >= 0
    }

    static func applying(to players: [DFSPlayer], signals: [String: DFSPregameSignal], games: [DFSSlateGame], sport: String, now: Date = Date()) -> [DFSPlayer] {
        guard !signals.isEmpty else { return players }
        let starts = Dictionary(games.map { ($0.id, $0.startTime) }, uniquingKeysWith: { a, _ in a })
        var announced = Set<String>()
        let adjusted = players.map { original in
            guard let signal = signals[original.id], let start = starts[signal.gameID],
                  valid(signal, for: original, start: start, now: now) else { return original }
            var player = original
            // These are generator-only value copies. Never rewrite salaries or actual FPTS.
            player = DFSPlayer(id: original.id, name: original.name, team: original.team, position: original.position,
                salary: original.salary, projectedPoints: signal.out ? 0 : signal.projection,
                gameID: original.gameID, injuryStatus: signal.out ? "O" : (signal.starter || ["O", "D", "IR", "IL"].contains(original.injuryStatus ?? "") ? nil : original.injuryStatus),
                battingOrder: signal.battingOrder ?? original.battingOrder,
                isConfirmedActive: original.isConfirmedActive || signal.starter, gamesPlayed: original.gamesPlayed)
            player.playedRecently = original.playedRecently || signal.starter
            player.isStartingGoalie = !signal.out && (sport == "NHL" && original.position == "G" && signal.roleKnown == true ? signal.starter : original.isStartingGoalie)
            player.nflDepthRank = original.nflDepthRank
            if sport == "NFL", NFLDFSBotPolicy.isRegularSeason(on: start) {
                if let rank = signal.nflDepthRank, rank >= 0 { player.nflDepthRank = rank }
                if !signal.out {
                    if signal.starter { announced.insert(player.id) }
                    else if signal.questionable == true { player.injuryStatus = "Q" }
                    else if signal.questionable == false { player.injuryStatus = nil }
                }
            }
            return player
        }
        return announced.isEmpty ? adjusted : NFLDFSBotPolicy.prioritizingStarters(adjusted, announced: announced)
    }
}
