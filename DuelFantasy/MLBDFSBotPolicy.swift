import Foundation

/// Starting-lineup evidence, separate from a salary listing or a substitute's
/// inherited batting-order slot in ESPN's final box score.
nonisolated enum MLBDFSLineupStatus {
    static func isStarter(_ row: [String: Any]) -> Bool {
        (row["starter"] as? Bool) ?? ((row["starter"] as? Int) == 1)
    }

    static func battingOrder(_ row: [String: Any]) -> Int? {
        guard isStarter(row) else { return nil }
        let order = (row["batOrder"] as? Int) ?? (row["batOrder"] as? String).flatMap(Int.init) ?? 0
        return (1...9).contains(order) ? order : nil
    }
}

nonisolated enum MLBDFSBotPolicy {
    static func isPitcher(_ player: DFSPlayer) -> Bool {
        ["SP", "P"].contains(player.position.uppercased())
    }

    static func starters(from players: [DFSPlayer]) -> [DFSPlayer] {
        var seen = Set<String>()
        return players.filter { p in
            let status = (p.injuryStatus ?? "").uppercased()
            return p.salary > 0 && !["O", "D", "OUT", "IR"].contains(status) && !status.hasPrefix("IL")
                && (isPitcher(p) || (p.battingOrder.map { (1...9).contains($0) } ?? false))
                && seen.insert(p.id).inserted
        }
    }

    /// A partial lineup announcement cannot supply a complete showdown field.
    /// Require all nine batting slots and the probable starter for both teams.
    static func hasCompleteLineups(_ players: [DFSPlayer]) -> Bool {
        let pool = starters(from: players)
        let teams = Dictionary(grouping: pool, by: \.team)
        guard teams.count == 2, teams[""] == nil else { return false }
        return teams.values.allSatisfy { team in
            Set(team.compactMap(\.battingOrder)) == Set(1...9) && team.contains(where: isPitcher)
        }
    }

    static func isDiverseField(_ lineups: [[String]], lineupSize: Int) -> Bool {
        guard lineups.allSatisfy({ $0.count == lineupSize && Set($0).count == lineupSize }) else { return false }
        guard lineups.count > 20 else { return true }
        // FLEX order changes do not count as different rosters. This also
        // rejects a field rotating MVP among the same six 100%-owned players.
        return Set(lineups.map { $0.sorted().joined(separator: "|") }).count > lineups.count / 8
    }

    static func generateShowdown(from players: [DFSPlayer], salaryCap: Int, lineupSize: Int) -> [String] {
        guard lineupSize == 6, hasCompleteLineups(players) else { return [] }
        let pool = starters(from: players)
        let pitchers = pool.filter(isPitcher)
        let batters = pool.filter { !isPitcher($0) }
        // Mix pitching-heavy and hitting-heavy builds. Do not force both
        // pitchers into every lineup merely to reach an absolute spend floor.
        let roll = Double.random(in: 0..<1)
        let pitcherCount = roll < 0.2 ? 0 : (roll < 0.7 ? 1 : 2)
        let batterCount = lineupSize - pitcherCount
        guard pitchers.count >= pitcherCount, batters.count >= batterCount else { return [] }
        let top = Array(pitchers.sorted { $0.salary > $1.salary }.prefix(pitcherCount))
            + Array(batters.sorted { $0.salary > $1.salary }.prefix(batterCount))
        let ceiling = min(salaryCap, top.reduce(0) { $0 + $1.salary } + (top.map(\.salary).max() ?? 0) / 2)
        // Some slates cannot spend $46K without the same six players. Budget
        // discipline is relative to what THIS roster construction can spend.
        let target = Int(Double(ceiling) * Double.random(in: 0.88...0.97))
        let sharpness = Double.random(in: 1.5...3.0)
        func weight(_ p: DFSPlayer) -> Double {
            let salarySignal = Double(p.salary) / 1000
            let projection = p.projectedPoints.isFinite ? max(0, p.projectedPoints) : 0
            let signal = projection > 0 ? (projection + salarySignal) / 2 : salarySignal
            let orderBoost = p.battingOrder.map { 1 + Double(9 - $0) * 0.025 } ?? 1
            return pow(max(signal, 0.1), sharpness) * orderBoost
        }
        func pick(_ candidates: [DFSPlayer]) -> DFSPlayer {
            let weights = candidates.map(weight)
            var roll = Double.random(in: 0..<weights.reduce(0, +))
            for (p, w) in zip(candidates, weights) {
                roll -= w
                if roll <= 0 { return p }
            }
            return candidates[candidates.count - 1]
        }
        func draft(_ candidates: [DFSPlayer], count: Int) -> [DFSPlayer] {
            var remaining = candidates
            var selected: [DFSPlayer] = []
            for _ in 0..<count {
                let p = pick(remaining)
                selected.append(p)
                remaining.removeAll { $0.id == p.id || dfsOwnershipNameKey($0.name) == dfsOwnershipNameKey(p.name) }
                if remaining.isEmpty { break }
            }
            return selected
        }
        var best: [DFSPlayer] = []
        var bestSpend = 0
        for _ in 0..<40 {
            let selected = draft(pitchers, count: pitcherCount) + draft(batters, count: batterCount)
            guard selected.count == lineupSize,
                  Set(selected.map { dfsOwnershipNameKey($0.name) }).count == lineupSize,
                  Set(selected.map(\.team)).count == 2 else { continue }
            let mvp = pick(selected)
            let lineup = [mvp] + selected.filter { $0.id != mvp.id }.shuffled()
            let spend = selected.reduce(0) { $0 + $1.salary } + mvp.salary / 2
            guard spend <= salaryCap else { continue }
            if spend >= target { return lineup.map(\.id) }
            if spend > bestSpend { best = lineup; bestSpend = spend }
        }
        return best.map(\.id)
    }
}
