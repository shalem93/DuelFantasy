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
        BBTConfig.nfl.positions.flatMap { position in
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
            let remaining = BBTConfig.nfl.budget - entry.spent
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

    @Test func nbaFieldUsesThirteenManGFCRostersAtTwoDollarsAndUp() {
        let config = BBTConfig.nba
        let nbaPool = config.positions.flatMap { position in
            [65, 52, 40, 31, 24, 18, 13, 9, 6, 4, 3, 2, 2, 2, 2].enumerated().map {
                player("\(position)-\($0.offset)", position, $0.element)
            } + (0..<30).map { player("unpriced-\(position)-\($0)", position, 1) }
        }
        let field = BBTBotDrafter.generate(pool: nbaPool, config: config, count: 500, seedSalt: config.tournamentID)
        #expect(field.count == 500)
        let byID = Dictionary(uniqueKeysWithValues: nbaPool.map { ($0.id, $0) })
        for entry in field {
            #expect(entry.picks.count == 13)
            #expect(entry.picks.allSatisfy { $0.price >= 2 })
            #expect(BBTRosterRules.violation(for: entry.picks.compactMap { byID[$0.playerID] }, config: config) == nil)
        }
        let stored = try! BBTBotField.encode(field)
        #expect(BBTBotField.restore(stored, pool: [], rosterSize: config.rosterSize).count == 500)
    }

    @Test func nbaWeeksStartOnOpeningNightAndCoverTheRegularSeason() {
        let config = BBTConfig.nba
        let cal = Calendar(identifier: .gregorian)
        let w1 = config.weekDateRange(week: 1)
        #expect(cal.dateComponents([.month, .day], from: w1.start) == DateComponents(month: 10, day: 20))
        let w2 = config.weekDateRange(week: 2)
        #expect(cal.dateComponents([.month, .day], from: w2.start) == DateComponents(month: 10, day: 26))
        #expect(w1.end < w2.start.addingTimeInterval(BestBallSeasonHelper.dayRolloverHours * 3600 + 1))
        let last = config.weekDateRange(week: config.totalWeeks)
        #expect(cal.dateComponents([.year, .month, .day], from: last.start) == DateComponents(year: 2027, month: 4, day: 5))
    }

    @Test func nbaLineupStartsEightAcrossGuardsForwardsAndCenters() {
        let picks = ["G1", "G2", "G3", "G4", "F1", "F2", "F3", "C1", "C2"].map {
            BBTPick(playerID: $0, name: $0, team: "X", position: String($0.prefix(1)), price: 2)
        }
        let points: [String: Double] = ["G1": 100, "G2": 90, "G3": 80, "G4": 70, "F1": 60, "F2": 50, "F3": 40, "C1": 30, "C2": 20]
        // UTIL takes the best leftover guard; the second center sits.
        let total = BBTScoringEngine.weekPoints(picks: picks, playerPoints: points, constraints: BBTConfig.nba.lineupConstraints)
        #expect(total == 100 + 90 + 80 + 70 + 60 + 50 + 40 + 30)
    }
}
