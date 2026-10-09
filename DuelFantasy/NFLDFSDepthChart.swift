import Foundation

/// Ordered offense depth from ESPN. WR1/WR2/WR3 are separate rows: merge
/// their first players before their backups, rather than treating every WR
/// row's second string as another starter.
nonisolated struct NFLDFSDepthChart: Sendable {
    struct Athlete: Sendable {
        let id: String
        let unavailable: Bool
    }
    let rows: [String: [[Athlete]]]

    static func parse(_ data: Data) -> NFLDFSDepthChart? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let charts = json["depthchart"] as? [[String: Any]] else { return nil }
        var rows: [String: [[Athlete]]] = [:]
        for chart in charts {
            guard let positions = chart["positions"] as? [String: [String: Any]],
                  positions.values.contains(where: { ($0["position"] as? [String: Any])?["abbreviation"] as? String == "QB" }) else { continue }
            for key in positions.keys.sorted() {
                guard let row = positions[key], let position = row["position"] as? [String: Any],
                      let abbreviation = position["abbreviation"] as? String,
                      ["QB", "RB", "WR", "TE"].contains(abbreviation),
                      let athletes = row["athletes"] as? [[String: Any]] else { continue }
                let parsed = athletes.compactMap { athlete -> Athlete? in
                    guard let id = athlete["id"] as? String else { return nil }
                    let statuses = (athlete["injuries"] as? [[String: Any]] ?? []).compactMap { $0["status"] as? String }
                    return Athlete(id: "nfl-" + id, unavailable: statuses.contains(where: NFLDFSBotPolicy.isUnavailable))
                }
                if !parsed.isEmpty { rows[abbreviation, default: []].append(parsed) }
            }
            break // use one offensive formation, not duplicate formations
        }
        guard ["QB", "RB", "WR", "TE"].allSatisfy({ !(rows[$0] ?? []).isEmpty }) else { return nil }
        return NFLDFSDepthChart(rows: rows)
    }

    func ranks(excludingUnavailable: Bool) -> [String: Int] {
        var ranks: [String: Int] = [:]
        for position in ["QB", "RB", "WR", "TE"] {
            let positionRows = (rows[position] ?? []).map { row in
                excludingUnavailable ? row.filter { !$0.unavailable } : row
            }
            let depth = positionRows.map(\.count).max() ?? 0
            var rank = 0
            for level in 0..<depth {
                for row in positionRows where level < row.count {
                    let athlete = row[level]
                    guard ranks[athlete.id] == nil else { continue }
                    rank += 1
                    ranks[athlete.id] = rank
                }
            }
        }
        return ranks
    }
}

nonisolated enum NFLDFSBotPolicy {
    static func isUnavailable(_ status: String) -> Bool {
        let value = status.uppercased().replacingOccurrences(of: "-", with: " ")
        return ["O", "OUT", "D", "DOUBTFUL", "IR", "INACTIVE"].contains(value)
            || value.contains("INJURED RESERVE") || value.hasPrefix("IL")
            || value.contains("SUSPEND") || value.contains("PUP")
    }

    static func isRegularSeason(on date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar.component(.month, from: date) != 8
    }

    /// A salary listing does not establish a playing role. Unknown depth
    /// stays out of bot drafts until the provider has a usable chart.
    /// Kickers are the exception alongside DST: the depth chart only ranks
    /// QB/RB/WR/TE, the slate keeps one priced kicker per team, and a
    /// healthy priced kicker is that team's kicker. Without this, every
    /// regular-season showdown field drafted kickers at exactly 0%.
    static func isEligible(_ player: DFSPlayer) -> Bool {
        guard !isUnavailable(player.injuryStatus ?? "") else { return false }
        if player.position == "DST" || player.position == "K" { return true }
        guard let rank = player.nflDepthRank, rank > 0 else { return false }
        switch player.position {
        case "QB": return rank == 1
        case "RB", "TE": return rank <= 2
        case "WR": return rank <= 3
        default: return false
        }
    }

    /// Re-rank each team's depth after removing players the slate marks
    /// unavailable. Depth ranks come from ESPN's chart, which can lag a
    /// late scratch — DK's board flagged Baker Mayfield OUT, the chart still
    /// had him QB1, and Jalon Daniels (QB2) stayed ineligible: TB had NO
    /// draftable quarterback and the starter sat at 0% in a 2-QB showdown.
    static func promotingPastUnavailable(_ players: [DFSPlayer]) -> [DFSPlayer] {
        var out = players
        let groups = Dictionary(grouping: players.indices.filter { (players[$0].nflDepthRank ?? 0) > 0 }) {
            "\(players[$0].team)|\(players[$0].position)"
        }
        for (_, idxs) in groups {
            let ordered = idxs.sorted { (players[$0].nflDepthRank ?? 99) < (players[$1].nflDepthRank ?? 99) }
            var rank = 0
            for i in ordered {
                if isUnavailable(players[i].injuryStatus ?? "") { continue }
                rank += 1
                if rank != players[i].nflDepthRank { out[i].nflDepthRank = rank }
            }
        }
        return out
    }

    static func weight(_ player: DFSPlayer) -> Double {
        switch (player.position, player.nflDepthRank ?? 0) {
        case ("RB", 2): return 0.6
        case ("TE", 2): return 0.3
        case ("WR", 3): return 0.75
        // Kickers draft off salary like everyone else but real showdown
        // fields keep them under the skill players (and rarely captain).
        case ("K", _): return 0.5
        default: return 1
        }
    }
}
