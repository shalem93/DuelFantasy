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

    /// Every slot must be filled before a bot field can be marked complete.
    static func isCompleteField(_ lineups: [[String]], expectedCount: Int, lineupSize: Int) -> Bool {
        lineups.count == expectedCount && lineups.allSatisfy {
            $0.count == lineupSize && Set($0).count == lineupSize
        }
    }

    static func generateShowdown(from players: [DFSPlayer], salaryCap: Int, lineupSize: Int) -> [String] {
        guard lineupSize == 6, hasCompleteLineups(players) else { return [] }
        let pool = starters(from: players).sorted { $0.salary < $1.salary }
        let nameKeys = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, dfsOwnershipNameKey($0.name)) })
        func nameKey(_ player: DFSPlayer) -> String { nameKeys[player.id] ?? player.id }
        let pitchers = pool.filter(isPitcher)
        let batters = pool.filter { !isPitcher($0) }
        let roll = Double.random(in: 0..<1)
        let preferredPitchers = roll < 0.2 ? 0 : (roll < 0.7 ? 1 : 2)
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

        // Find the cheapest legal completion, including the other team and
        // distinct athletes (a two-way player cannot fill two roster spots).
        // There are only two starting pitchers, so exhaust their combinations
        // and choose the cheapest eligible bats for each combination.
        func cheapestCompletion(_ available: [DFSPlayer], pitchersNeeded: Int,
                                battersNeeded: Int, teams: Set<String>) -> [DFSPlayer]? {
            guard pitchersNeeded >= 0, battersNeeded >= 0 else { return nil }
            let arms = available.filter(isPitcher)
            var armSets: [[DFSPlayer]] = []
            if pitchersNeeded == 0 { armSets = [[]] }
            if pitchersNeeded == 1 { armSets = arms.map { [$0] } }
            if pitchersNeeded == 2 {
                for a in arms.indices {
                    for b in arms.indices where b > a {
                        if nameKey(arms[a]) != nameKey(arms[b]) {
                            armSets.append([arms[a], arms[b]])
                        }
                    }
                }
            }
            var best: [DFSPlayer]?
            var bestCost = Int.max
            for selectedArms in armSets {
                var names = Set(selectedArms.map { nameKey($0) })
                let bats = available.filter { !isPitcher($0) }
                    .filter { names.insert(nameKey($0)).inserted }
                guard bats.count >= battersNeeded else { continue }
                var selectedBats = Array(bats.prefix(battersNeeded))
                let represented = teams.union(selectedArms.map(\.team)).union(selectedBats.map(\.team))
                if represented.count < 2 {
                    guard battersNeeded > 0,
                          let other = bats.first(where: { !represented.contains($0.team) }) else { continue }
                    selectedBats[battersNeeded - 1] = other
                }
                let completion = selectedArms + selectedBats
                guard teams.union(completion.map(\.team)).count == 2 else { continue }
                let cost = completion.reduce(0) { $0 + $1.salary }
                if cost < bestCost { best = completion; bestCost = cost }
            }
            return best
        }

        // Draft only choices that leave enough budget for the remaining slots.
        // Rejection sampling used to fail on expensive two-pitcher builds and
        // return [], even though cheaper legal combinations existed.
        for pitcherCount in [preferredPitchers] + (0...2).filter({ $0 != preferredPitchers }).shuffled() {
            let batterCount = lineupSize - pitcherCount
            guard pitchers.count >= pitcherCount, batters.count >= batterCount else { continue }
            let top = Array(pitchers.sorted { $0.salary > $1.salary }.prefix(pitcherCount))
                + Array(batters.sorted { $0.salary > $1.salary }.prefix(batterCount))
            let ceiling = min(salaryCap, top.reduce(0) { $0 + $1.salary } + (top.map(\.salary).max() ?? 0) / 2)
            let target = Int(Double(ceiling) * Double.random(in: 0.88...0.97))
            var best: [DFSPlayer] = []
            var bestSpend = 0
            for _ in 0..<8 {
                var selected: [DFSPlayer] = []
                var available = pool
                var armsNeeded = pitcherCount
                var batsNeeded = batterCount
                var spent = 0
                while selected.count < lineupSize {
                    let teams = Set(selected.map(\.team))
                    let affordable = available.filter { candidate in
                        let armsLeft = armsNeeded - (isPitcher(candidate) ? 1 : 0)
                        let batsLeft = batsNeeded - (isPitcher(candidate) ? 0 : 1)
                        let remaining = available.filter {
                            $0.id != candidate.id && nameKey($0) != nameKey(candidate)
                        }
                        guard let completion = cheapestCompletion(remaining, pitchersNeeded: armsLeft,
                                                                 battersNeeded: batsLeft, teams: teams.union([candidate.team])) else { return false }
                        let cost = candidate.salary + (selected.isEmpty ? candidate.salary / 2 : 0)
                        return spent + cost + completion.reduce(0, { $0 + $1.salary }) <= salaryCap
                    }
                    guard !affordable.isEmpty else { break }
                    let chosen = pick(affordable)
                    spent += chosen.salary + (selected.isEmpty ? chosen.salary / 2 : 0)
                    selected.append(chosen)
                    if isPitcher(chosen) { armsNeeded -= 1 } else { batsNeeded -= 1 }
                    available.removeAll { $0.id == chosen.id || nameKey($0) == nameKey(chosen) }
                }
                guard selected.count == lineupSize else { break }
                if spent >= target { return selected.map(\.id) }
                if spent > bestSpend { best = selected; bestSpend = spent }
            }
            if !best.isEmpty { return best.map(\.id) }
        }
        // No legal six-player roster fits this salary cap. The caller must
        // defer generation instead of publishing a bot with no players.
        return []
    }
}
