import Foundation

/// Just the locked draft metadata. Retaining the entire tournament record
/// would also keep its bot field in the standings cache.
struct DFSFinalLineupBoard {
    let tournamentID: String
    let salaries: [String: Int]
    let positions: [String: String]
    let singleGame: Bool
    private let gameIDs: Set<String>

    init(tournamentID: String, metadata: DFSTournamentRecord?) {
        self.tournamentID = tournamentID
        let saved = metadata?.id == tournamentID ? metadata : nil
        salaries = saved?.playerSalaries ?? [:]
        positions = saved?.playerPositions ?? [:]
        singleGame = saved?.isSingleGame ?? (tournamentID.contains("-sg-") || tournamentID.hasPrefix("ufc-"))
        if let suffix = tournamentID.range(of: "-sg-"),
           let id = tournamentID[suffix.upperBound...].split(separator: "-").first {
            gameIDs = [String(id)]
        } else {
            gameIDs = Set(saved?.windowGameIDs ?? [])
        }
    }

    func input(records: [DFSTournamentResultRecord], stats: [String: DFSPlayerLiveStats]) -> DFSOptimalLineup.Input? {
        guard let first = records.first(where: { $0.tournamentID == tournamentID && !$0.lineupPlayerIDs.isEmpty }),
              let prefix = tournamentID.split(separator: "-").first else { return nil }
        let sport = prefix.uppercased()
        let size = singleGame ? 6 : first.lineupPlayerIDs.count
        guard (1...10).contains(size) else { return nil }
        let slots = DFSViewModel.optimalLineupSlots(sport: sport, size: size, singleGame: singleGame)
        let needsPosition = !singleGame && slots.contains { $0 != "FLEX" }
        var prices = salaries
        var names: [String: String] = [:]
        var points: [String: Double] = [:]
        // Results store slot-adjusted values. The tournament price map
        // and the box scores already use base values, including for MVPs.
        for record in records where record.tournamentID == tournamentID {
            for (index, id) in record.lineupPlayerIDs.enumerated() {
                let mvp = singleGame && index == 0
                if names[id] == nil, index < record.lineupPlayerNames.count {
                    let name = record.lineupPlayerNames[index]
                    if name != id && DFSSubmittedPlayer.hasName(name) { names[id] = name }
                }
                if (prices[id] ?? 0) <= 0, let salary = record.playerSalaries?[id], salary > 0 {
                    prices[id] = mvp ? salary - salary / 3 : salary
                }
                if (points[id] ?? 0) == 0, let value = record.playerPoints?[id], value.isFinite {
                    points[id] = mvp ? value / 1.5 : value
                }
            }
        }

        // Include undrafted players on the salary board. An unrelated game
        // from the same date must never supply a score for this contest.
        var scored: [(DFSPlayer, Double)] = []
        var seen = Set<String>()
        for id in prices.keys.sorted() {
            guard let salary = prices[id], (1...50000).contains(salary) else { continue }
            var row = stats[id]
            if let game = row?.gameID, !gameIDs.isEmpty && !gameIDs.contains(game) { row = nil }
            let position = id.hasSuffix("-sp") ? "SP" : positions[id] ?? ""
            if needsPosition && position.isEmpty { continue }
            var score = points[id]
            if let row, row.gameFinal, !DFSViewModel.isNameOnlyStatRow(row),
               score == nil || (score == 0 && row.fantasyPoints > 0) {
                score = row.fantasyPoints
            }
            guard let score, score.isFinite else { continue }
            let boxName = row.flatMap { DFSSubmittedPlayer.hasName($0.name) ? $0.name : nil }
            guard let name = boxName ?? names[id] else { continue }
            let team = row?.team ?? ""
            let role = sport == "MLB" && ["P", "SP", "RP"].contains(position) ? "pitcher" : ""
            let key = "\(team)|\(dfsOwnershipNameKey(name))|\(role)"
            guard seen.insert(key).inserted else { continue }
            let player = DFSPlayer(id: id, name: name, team: team, position: position,
                                   salary: salary, projectedPoints: 0, gameID: row?.gameID)
            scored.append((player, score))
        }
        return DFSViewModel.optimalLineupInput(tournamentID: tournamentID, sport: sport, slots: slots,
                                               cap: 50000, singleGame: singleGame, scored: scored)
    }
}

extension DFSViewModel {
    func finalOptimalLineupInput(for tournamentID: String) -> DFSOptimalLineup.Input? {
        guard let board = pastTournamentBoard, board.tournamentID == tournamentID else { return nil }
        return board.input(records: pastTournamentResultRecords,
                           stats: pastTournamentStatsTarget == tournamentID ? pastTournamentPlayerStats : [:])
    }
}
