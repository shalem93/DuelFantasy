import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct BestBallTournamentBotTests {
    private func player(_ id: String, _ position: String, _ price: Int) -> BBTPlayer {
        BBTPlayer(id: id, name: id, team: id, position: position, price: price, adp: Double(200 - price), projectedPoints: 100)
    }

    private var pool: [BBTPlayer] {
        BBTConfig.positions.flatMap { position in
            [60, 45, 32, 24, 18, 14, 10, 8, 6, 4, 3, 2, 2, 2, 2, 2].enumerated().map {
                player("\(position)-\($0.offset)", position, $0.element)
            } + (0..<50).map { player("unranked-\(position)-\($0)", position, 1) }
        }
    }

    @Test func fullFieldHasNoDollarPlayersAndCoversEveryPosition() {
        let field = BBTBotDrafter.generate(pool: pool, seedSalt: "test-season")
        #expect(field.count == 5000)
        #expect(Set(field.map(\.entryName)).count == 5000)
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        for entry in field {
            #expect(entry.picks.allSatisfy { $0.price >= 2 })
            #expect(entry.picks.filter { $0.position == "QB" }.count >= 2)
            #expect(entry.picks.filter { $0.position == "TE" }.count >= 2)
            #expect(BBTRosterRules.violation(for: entry.picks.compactMap { byID[$0.playerID] }) == nil)
        }
    }

    @Test func reservesActualPositionCostsInsteadOfTwoDollarsPerSlot() {
        let constrained = (0..<2).map { player("QB-\($0)", "QB", 35) }
            + (0..<2).map { player("TE-\($0)", "TE", 20) }
            + (0..<5).map { player("RB-\($0)", "RB", 2) }
            + (0..<7).map { player("WR-\($0)", "WR", 2) }
            + [player("tempting-star", "WR", 100)]
        let field = BBTBotDrafter.generate(pool: constrained, count: 100, seedSalt: "scarce-positions")
        #expect(field.count == 100)
        #expect(field.allSatisfy { $0.picks.count == 15 && $0.spent <= 200 })
        #expect(field.allSatisfy { !$0.picks.contains { $0.playerID == "tempting-star" } })
    }

    @Test func neverFallsBackToDollarBackupsWhenEligiblePoolIsIncomplete() {
        let missingQuarterbacks = pool.filter { $0.position != "QB" || $0.price == 1 }
        #expect(BBTBotDrafter.generate(pool: missingQuarterbacks, count: 10, seedSalt: "missing-qbs").isEmpty)
    }

    @Test func spendsLeftoverBudgetWhenAPositionUpgradeIsAvailable() {
        let field = BBTBotDrafter.generate(pool: pool, count: 50, seedSalt: "use-budget")
        for entry in field {
            let used = Set(entry.picks.map(\.playerID))
            let remaining = BBTConfig.budget - entry.spent
            #expect(!entry.picks.contains { pick in
                pool.contains { candidate in
                    candidate.position == pick.position && !used.contains(candidate.id)
                        && candidate.price > pick.price && candidate.price - pick.price <= remaining
                }
            })
        }
    }

    @Test func samePoolAndSeedProduceSameFieldRegardlessOfProviderOrder() {
        let first = BBTBotDrafter.generate(pool: pool, count: 25, seedSalt: "stable")
        let second = BBTBotDrafter.generate(pool: pool.reversed(), count: 25, seedSalt: "stable")
        #expect(first == second)
    }

    @Test func savedFieldRetainsPricesAndPlayersAfterProviderChanges() throws {
        let field = BBTBotDrafter.generate(pool: pool, count: 25, seedSalt: "saved")
        let stored = try BBTBotField.encode(field)
        let wire = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: stored)) as! [[String: Any]]
        #expect(BBTBotField.restore(wire, pool: []) == field)
        let repriced = pool.map { player($0.id, $0.position, 1) }
        #expect(BBTBotField.restore(wire, pool: repriced) == field)
    }
}
