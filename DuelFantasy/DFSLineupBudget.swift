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

    static func isValid(playerIDs: [String], salaries: [String: Int], salaryCap: Int,
                        lineupSize: Int, isSingleGame: Bool) -> Bool {
        guard lineupSize > 0, playerIDs.count == lineupSize,
              let total = total(playerIDs: playerIDs, salaries: salaries, isSingleGame: isSingleGame) else { return false }
        return total <= salaryCap
    }
}
