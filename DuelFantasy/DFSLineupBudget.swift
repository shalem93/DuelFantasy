import Foundation

/// Base salaries stay frozen; slot zero costs 1.5× only in captain formats.
/// Unknown prices, repeated players and incomplete builds cannot pass as cheap.
nonisolated enum DFSLineupBudget {
    static func total(playerIDs: [String], salaries: [String: Int], isSingleGame: Bool) -> Int? {
        guard !playerIDs.isEmpty, Set(playerIDs).count == playerIDs.count else { return nil }
        var total = 0
        for (index, id) in playerIDs.enumerated() {
            guard let salary = salaries[id], salary > 0, salary <= Int.max / 2 else { return nil }
            let cost = isSingleGame && index == 0 ? salary + salary / 2 : salary
            let (sum, overflow) = total.addingReportingOverflow(cost)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    /// Old bot caches sometimes carry refreshed prices while the contest's
    /// original salary board still prices the unchanged draft legally. Keep a
    /// legal draft snapshot; otherwise accept only the complete, legal contest
    /// board. Never combine the cheapest price per player or scale a total.
    static func savedBotSalaries(playerIDs: [String], saved: [String: Int], contest: [String: Int],
                                 salaryCap: Int, lineupSize: Int, isSingleGame: Bool) -> [String: Int]? {
        let draft = contest.merging(saved.filter { $0.value > 0 }) { _, saved in saved }
        for board in [draft, contest] {
            if isValid(playerIDs: playerIDs, salaries: board, salaryCap: salaryCap,
                       lineupSize: lineupSize, isSingleGame: isSingleGame) {
                return Dictionary(uniqueKeysWithValues: playerIDs.map { ($0, board[$0]!) })
            }
        }
        return nil
    }

    static func isValid(playerIDs: [String], salaries: [String: Int], salaryCap: Int,
                        lineupSize: Int, isSingleGame: Bool) -> Bool {
        guard lineupSize > 0, playerIDs.count == lineupSize,
              let total = total(playerIDs: playerIDs, salaries: salaries, isSingleGame: isSingleGame) else { return false }
        return total <= salaryCap
    }
}
