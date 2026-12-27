import Foundation

/// A snapshot of the contest board and actual scores. No entry or bot field is
/// required. Eligibility is captured before moving the search off the UI thread.
nonisolated struct DFSOptimalLineup: Sendable {
    struct Candidate: Equatable, Sendable {
        let player: DFSPlayer
        let points: Double
        let eligible: Int
    }

    struct Input: Equatable, Sendable {
        let tournamentID: String
        let slots: [String]
        let salaryCap: Int
        let isSingleGame: Bool
        let candidates: [Candidate]
    }

    struct Pick: Identifiable, Sendable {
        let player: DFSPlayer
        let slot: String
        let salary: Int
        let points: Double
        var id: String { player.id }
    }

    let picks: [Pick]
    let salary: Int
    let points: Double

    private struct Partial {
        let salary: Int
        let points: Double
        var indices: [Int]
    }

    /// Exact 0/1 knapsack over filled roster slots. Each mask keeps only
    /// lineups that score more than every cheaper lineup with the same slots.
    /// Future players can extend either lineup, so pruning is lossless.
    @concurrent static func solve(_ input: Input) async -> DFSOptimalLineup? {
        let slots = input.slots
        guard (1...10).contains(slots.count), input.salaryCap > 0,
              input.candidates.count >= slots.count else { return nil }
        let full = (1 << slots.count) - 1
        var states = [[Partial]](repeating: [], count: full + 1)
        states[0] = [Partial(salary: 0, points: 0, indices: Array(repeating: -1, count: slots.count))]

        // Equivalent slots (e.g. three WRs) always fill left to right.
        let openSlots = (0..<full).map { mask in
            var open = 0
            var seen = Set<String>()
            for i in slots.indices where mask & (1 << i) == 0 && seen.insert(slots[i]).inserted {
                open |= 1 << i
            }
            return open
        }

        // Process similar positions together. Once all centers are past,
        // for example, only rosters already holding a center can finish.
        let order = input.candidates.indices.sorted { input.candidates[$0].eligible < input.candidates[$1].eligible }
        var remaining = Array(repeating: 0, count: order.count + 1)
        for i in order.indices.reversed() {
            remaining[i] = remaining[i + 1] | input.candidates[order[i]].eligible
        }
        guard remaining[0] == full else { return nil }
        for (step, index) in order.enumerated() {
            guard !Task.isCancelled else { return nil }
            let candidate = input.candidates[index]
            let required = full & ~remaining[step]
            // Descending masks prevent using this player again in another slot.
            for mask in (required..<full).reversed() where mask & required == required && !states[mask].isEmpty {
                var options = openSlots[mask] & candidate.eligible
                while options != 0 {
                    let slot = options.trailingZeroBitCount
                    options &= options - 1
                    let destination = mask | (1 << slot)
                    let mvp = input.isSingleGame && slot == 0
                    let cost = candidate.player.salary + (mvp ? candidate.player.salary / 2 : 0)
                    let points = candidate.points * (mvp ? 1.5 : 1)
                    let source = states[mask]
                    guard source[0].salary <= input.salaryCap - cost else { continue }
                    let existing = states[destination]
                    // Both lists are ordered by salary. Merge in one pass,
                    // keeping the better score at equal cost.
                    var merged: [Partial] = []
                    merged.reserveCapacity(existing.count + source.count)
                    var old = 0
                    for base in source {
                        let salary = base.salary + cost
                        if salary > input.salaryCap { break }
                        while old < existing.count && existing[old].salary < salary {
                            let prior = existing[old]
                            if prior.points > (merged.last?.points ?? -.infinity) { merged.append(prior) }
                            old += 1
                        }
                        let score = base.points + points
                        if old < existing.count && existing[old].salary == salary && existing[old].points >= score { continue }
                        guard score > (merged.last?.points ?? -.infinity) else { continue }
                        var indices = base.indices
                        indices[slot] = index
                        merged.append(Partial(salary: salary, points: score, indices: indices))
                    }
                    for prior in existing.dropFirst(old) where prior.points > (merged.last?.points ?? -.infinity) {
                        merged.append(prior)
                    }
                    states[destination] = merged
                }
            }
        }

        guard let best = states[full].last else { return nil }
        let picks = slots.indices.map { slot -> Pick in
            let pick = input.candidates[best.indices[slot]]
            let mvp = input.isSingleGame && slot == 0
            return Pick(player: pick.player, slot: slots[slot],
                        salary: pick.player.salary + (mvp ? pick.player.salary / 2 : 0),
                        points: pick.points * (mvp ? 1.5 : 1))
        }
        return DFSOptimalLineup(picks: picks, salary: best.salary, points: best.points)
    }
}

extension DFSViewModel {
    // A resumed contest can have a placeholder with no slot labels after
    // the daily slate rolls over. Never optimize a positional sport as all FLEX.
    static func optimalLineupSlots(sport: String, size: Int, singleGame: Bool) -> [String] {
        if singleGame {
            return (0..<size).map { $0 == 0 ? "MVP" : "FLEX" }
        }
        switch sport {
        case "NBA": return NBARosterSlots.classic
        case "NCAAM": return NBARosterSlots.collegeClassic
        case "NFL": return ["QB", "RB", "RB", "WR", "WR", "WR", "TE", "FLEX", "DST"]
        case "CFB": return ["QB", "RB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX"]
        case "NHL": return ["C", "C", "W", "W", "D", "D", "UTIL", "UTIL", "G"]
        case "MLB": return ["P", "P", "C", "1B", "2B", "3B", "SS", "OF", "OF", "OF"]
        case "EPL", "UCL", "WC": return ["GK", "DEF", "DEF", "MID", "MID", "FWD", "FWD", "FLEX"]
        default: return Array(repeating: "FLEX", count: size)
        }
    }

    func optimalLineupInput(for tournamentID: String) -> DFSOptimalLineup.Input? {
        guard let contest = tournament, contest.id == tournamentID,
              livePointsBelongToSlate(ofParentTournamentID: tournamentID),
              (1...10).contains(contest.lineupSize) else { return nil }
        let slots = contest.rosterSlots ?? Self.optimalLineupSlots(sport: sport, size: contest.lineupSize, singleGame: contest.isSingleGame)
        guard slots.count == contest.lineupSize else { return nil }

        var scored: [(DFSPlayer, Double)] = []
        var golfers = Set<String>()
        let upcomingGames = Set(slateGames.lazy.filter { $0.state == "pre" }.map(\.id))
        // activePlayers already applies the contest window, frozen prices and
        // ID aliases. The builder's filtered list would drop completed games.
        for player in activePlayers {
            guard player.salary > 0, player.salary <= contest.salaryCap,
                  let points = livePlayerPoints[player.id], points.isFinite else { continue }
            let statGame = livePlayerStats[player.id]?.gameID
            if let gameID = player.gameID ?? statGame {
                if let statGame, gameID != statGame { continue }
                if let info = liveGameInfo[gameID] {
                    if info.isPostponed || info.state == "pre" { continue }
                } else if upcomingGames.contains(gameID), statGame == nil {
                    continue
                }
            }
            if sport == "PGA", !golfers.insert(RotoGrindersSalaryProvider.normalizeName(player.name)).inserted { continue }
            scored.append((player, points))
        }
        return Self.optimalLineupInput(tournamentID: tournamentID, sport: sport, slots: slots,
                                       cap: contest.salaryCap, singleGame: contest.isSingleGame, scored: scored)
    }

    static func optimalLineupInput(tournamentID: String, sport: String, slots: [String], cap: Int,
                                   singleGame: Bool, scored: [(DFSPlayer, Double)]) -> DFSOptimalLineup.Input {
        var masks: [String: Int] = [:]
        var candidates: [DFSOptimalLineup.Candidate] = []
        for (player, points) in scored {
            if masks[player.position] == nil {
                var mask = 0
                for i in slots.indices where positionFitsSlot(player.position, slot: slots[i], sport: sport, singleGame: singleGame) {
                    mask |= 1 << i
                }
                masks[player.position] = mask
            }
            guard let mask = masks[player.position], mask != 0 else { continue }
            candidates.append(.init(player: player, points: points, eligible: mask))
        }
        return .init(tournamentID: tournamentID, slots: slots, salaryCap: cap,
                     isSingleGame: singleGame, candidates: candidates)
    }
}
