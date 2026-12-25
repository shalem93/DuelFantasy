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
        let value = status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "-", with: " ")
        return ["O", "OUT", "D", "DOUBTFUL", "IR", "INACTIVE", "NFI", "SUSP", "NA", "PHYSICALLY UNABLE TO PERFORM"].contains(value)
            || value.contains("INJURED RESERVE") || value.hasPrefix("IL")
            || value.hasPrefix("SUSP") || value.contains("PUP")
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

    /// Announcements are stronger than a stale depth chart. A salary
    /// match (isConfirmedActive) or a projected start is not an announcement.
    static func prioritizingStarters(_ players: [DFSPlayer], announced: Set<String>) -> [DFSPlayer] {
        var result = players
        let groups = Dictionary(grouping: players.indices.filter {
            let p = players[$0]
            return p.gameID != nil && !p.team.isEmpty && ["QB", "RB", "WR", "TE"].contains(p.position)
                && ((p.nflDepthRank ?? 0) > 0 || announced.contains(p.id))
        }) { "\(players[$0].gameID ?? "")|\(players[$0].team)|\(players[$0].position)" }
        for group in groups.values {
            let starters = group.filter { announced.contains(players[$0].id) }
            guard let first = starters.first, starters.count <= (players[first].position == "WR" ? 3 : 1) else { continue }
            // Move announced players to the front without closing gaps left
            // by unpriced teammates or changing the order of other backups.
            func prior(_ index: Int) -> Int {
                let rank = players[index].nflDepthRank ?? 0
                return rank > 0 ? rank : Int.max
            }
            let promoted = starters.sorted { prior($0) < prior($1) }
            for (offset, i) in promoted.enumerated() { result[i].nflDepthRank = offset + 1 }
            for i in group where !announced.contains(players[i].id) {
                result[i].nflDepthRank = prior(i) + promoted.filter { prior($0) > prior(i) }.count
            }
        }
        return result
    }

    /// Protect starting roles when the absent veteran isn't on the priced
    /// slate. An unproven receiver or blocking TE can participate without
    /// getting a star projection just because he heads a formation.
    static func roleFloor(_ p: DFSPlayer, isSingleGame: Bool) -> Double? {
        guard p.salary > 0, (p.injuryStatus ?? "").isEmpty else { return nil }
        switch (p.position, p.nflDepthRank ?? 0) {
        case ("QB", 1): return 16
        case ("RB", 1): return 10
        case ("WR", 1...2), ("TE", 1):
            let ceiling = p.position == "TE" ? 7.0 : 9.0
            let price = Double(p.salary) / 1000
            return min(ceiling, isSingleGame ? max(3, price * 1.35) : max(6, price * 2))
        default: return nil
        }
    }

    /// Re-rank each team's depth after removing players the slate marks
    /// unavailable. Depth ranks come from ESPN's chart, which can lag a
    /// late scratch — DK's board flagged Baker Mayfield OUT, the chart still
    /// had him QB1, and Jalon Daniels (QB2) stayed ineligible: TB had NO
    /// draftable quarterback and the starter sat at 0% in a 2-QB showdown.
    static func promotingPastUnavailable(_ players: [DFSPlayer], pregameScratches: Set<String>? = nil) -> [DFSPlayer] {
        var out = players
        let groups = Dictionary(grouping: players.indices.filter { (players[$0].nflDepthRank ?? 0) > 0 }) {
            "\(players[$0].gameID ?? "")|\(players[$0].team)|\(players[$0].position)"
        }
        for (_, idxs) in groups {
            let ordered = idxs.sorted { (players[$0].nflDepthRank ?? 99) < (players[$1].nflDepthRank ?? 99) }
            // Only move up past known scratches. A missing price for QB1
            // is not evidence that the listed QB2 will start.
            var removed = 0
            for i in ordered {
                if isUnavailable(players[i].injuryStatus ?? "") {
                    if pregameScratches?.contains(players[i].id) ?? true { removed += 1 }
                    continue
                }
                if removed > 0, let rank = players[i].nflDepthRank { out[i].nflDepthRank = max(1, rank - removed) }
            }
        }
        return out
    }

    /// A frozen salary or season average can predate the scratch. In both
    /// classic and single-game contests use the missing lead back's
    /// pregame workload as a bounded estimate for his replacement, never his
    /// live production. The original estimate survives an OUT signal's zero.
    static func leadBackFloors(original: [DFSPlayer], adjusted: [DFSPlayer], games: [DFSSlateGame],
                               startedGameIDs: Set<String>, signals: [String: DFSPregameSignal],
                               isSingleGame: Bool = false, now: Date = Date()) -> [String: Double] {
        let backs = adjusted.indices.filter { adjusted[$0].position == "RB" && adjusted[$0].gameID != nil && !adjusted[$0].team.isEmpty }
        let groups = Dictionary(grouping: backs) { "\(adjusted[$0].gameID ?? "")|\(adjusted[$0].team)" }
        var floors: [String: Double] = [:]
        for group in groups.values {
            let ranked = group.filter { (adjusted[$0].nflDepthRank ?? 0) > 0 && !isUnavailable(adjusted[$0].injuryStatus ?? "") }
            guard let rank = ranked.compactMap({ adjusted[$0].nflDepthRank }).min() else { continue }
            let leaders = ranked.filter { adjusted[$0].nflDepthRank == rank }
            guard leaders.count == 1, let index = leaders.first, let gameID = adjusted[index].gameID,
                  let game = games.first(where: { $0.id == gameID }) else { continue }
            // A third-string player cannot inherit the lead workload
            // when the price feed simply omitted the second string.
            let ahead = Set(group.compactMap { adjusted[$0].nflDepthRank }.filter { $0 > 0 && $0 < rank })
            guard ahead.count == rank - 1 else { continue }
            let lead = adjusted[index]
            guard !["Q", "GTD", "QUESTIONABLE"].contains(lead.injuryStatus?.uppercased() ?? "") else { continue }
            for i in group where isUnavailable(adjusted[i].injuryStatus ?? "") {
                let absent = original[i]
                let absentRank = adjusted[i].nflDepthRank
                // The provider strips pregame scratches (rank 0). Require a
                // real RB1 and a more expensive, productive missing teammate.
                let compressed = rank == 1 && absentRank == 0 && absent.salary > lead.salary
                    && absent.projectedPoints >= 10 && absent.projectedPoints > original[index].projectedPoints
                // On an unadjusted chart the scratch may still be RB1.
                // A live injury cannot establish a new backfield role.
                let beforeLock = !startedGameIDs.contains(gameID) && game.startTime > now && game.state == "pre"
                let scratched = signals[absent.id].map {
                    $0.out && DFSPregameProjection.valid($0, for: absent, start: game.startTime, now: now)
                } ?? false
                let promoted = rank > 1 && absentRank == 1 && (beforeLock || scratched)
                guard compressed || promoted else { continue }
                // Discount the missing workload for committee usage. Cap the
                // inferred floor, never a better independent projection.
                // In showdown a lead back competes with every position for
                // FLEX. Start at the worker's normal RB starter estimate.
                let estimate = min(16, max(isSingleGame ? 10 : 12, absent.projectedPoints * 0.8))
                floors[lead.id] = max(floors[lead.id] ?? 0, estimate)
            }
        }
        return floors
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
