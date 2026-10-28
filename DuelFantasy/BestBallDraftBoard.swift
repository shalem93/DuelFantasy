import Foundation

/// The same injury priority is used on the board and in unattended drafts.
nonisolated enum BestBallDraftAvailability {
    static func label(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces) {
        case "ir", "injured reserve", "injured reserve/designated for return", "injured list", "il", "10 day il", "15 day il", "60 day il": return "IR"
        case "out", "o", "inactive", "suspended", "suspension", "susp": return "OUT"
        case "doubtful", "d": return "D"
        case "questionable", "q", "day-to-day", "day to day", "gtd": return "Q"
        case "probable", "p": return "P"
        default: return nil
        }
    }
    static func risk(_ raw: String?) -> Int {
        switch label(raw) {
        case "IR": return 5
        case "OUT": return 4
        case "D": return 3
        case "Q": return 2
        case "P": return 1
        default: return 0
        }
    }
    static func status(athlete: [String: Any]) -> String? {
        var statuses: [String] = []
        for injury in athlete["injuries"] as? [[String: Any]] ?? [] {
            if let status = injury["status"] as? String { statuses.append(status) }
            if let type = injury["type"] as? [String: Any], let description = type["description"] as? String { statuses.append(description) }
        }
        if let status = athlete["status"] as? [String: Any] {
            statuses += ["name", "type", "abbreviation"].compactMap { status[$0] as? String }
        }
        return statuses.compactMap(label).max { risk($0) < risk($1) }
    }
}

/// A complete board is saved before the server starts the first pick clock.
struct BestBallDraftBoard: Encodable {
    struct Player: Codable {
        let name: String
        let team: String
        let position: String
        let rank: Int
        let risk: Int
        let slots: [Int]
        let group: String
        let group_limit: Int
        var projected_points: Double? = nil
        var last_season_hr: Int? = nil
        var adp_ppr: Double? = nil
        var adp_2qb: Double? = nil
        var average_points: Double? = nil
        var injury_status: String? = nil

        func model(id: String, sport: String) -> BestBallPlayer {
            BestBallPlayer(id: id, name: name, team: team, position: position,
                projectedPoints: projected_points ?? 0, sport: sport, lastSeasonHR: last_season_hr ?? 0,
                adpPPR: adp_ppr, adp2QB: adp_2qb, avgPointsPerMatch: average_points,
                injuryStatus: injury_status ?? [1: "P", 2: "Q", 3: "D", 4: "OUT", 5: "IR"][risk])
        }
    }
    let players: [String: Player]
    let slotCount: Int

    init(league: BestBallLeague, players pool: [BestBallPlayer]) {
        let constraints = BestBallLineupConfig.requirements(for: league).constraints
        let slots = constraints.flatMap { Array(repeating: $0.eligible, count: $0.count) }
        slotCount = slots.count
        let superflex = league.nflSflexStarters > 0 || league.nflQbStarters > 1
        let ranked = pool.sorted { a, b in
            if league.isDingersOnly, a.lastSeasonHR != b.lastSeasonHR { return a.lastSeasonHR > b.lastSeasonHR }
            if league.sport == "NFL" {
                let x = a.adp(superflex: superflex) ?? .greatestFiniteMagnitude
                let y = b.adp(superflex: superflex) ?? .greatestFiniteMagnitude
                if x != y { return x < y }
            }
            if a.projectedPoints != b.projectedPoints { return a.projectedPoints > b.projectedPoints }
            return a.id < b.id
        }
        var result: [String: Player] = [:]
        for player in ranked {
            let eligible = slots.indices.filter { BestBallLineupConfig.fits(player.position, slots[$0]) }
            guard !eligible.isEmpty, !league.isDingersOnly || !BestBallLineupConfig.isPitcher(player.position) else { continue }
            let group = BestBallLineupConfig.draftGroup(player.position, sport: league.sport)
            let limit: Int
            if ["NFL", "CFB"].contains(league.sport), group == "QB" { limit = max(2, league.nflQbStarters + league.nflSflexStarters + 1) }
            else if league.sport == "EPL", group == "GK" { limit = max(2, league.eplGkStarters ?? 1) }
            else if league.sport == "NHL", group == "G" { limit = 3 }
            else { limit = max(3, Int(ceil(Double(league.rosterSize) * 0.4))) }
            result[player.id] = Player(name: player.name, team: player.team, position: player.position,
                rank: result.count + 1, risk: player.injuryRisk, slots: eligible, group: group, group_limit: limit,
                projected_points: player.projectedPoints, last_season_hr: player.lastSeasonHR,
                adp_ppr: player.adpPPR, adp_2qb: player.adp2QB, average_points: player.avgPointsPerMatch,
                injury_status: player.injuryStatus)
        }
        players = result
    }
}
