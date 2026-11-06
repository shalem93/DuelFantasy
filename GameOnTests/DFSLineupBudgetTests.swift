import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct DFSLineupBudgetTests {
    private func showdownPool() throws -> [DFSPlayer] {
        let url = try #require(Bundle(for: BudgetFixtureBundle.self).url(forResource: "ncaam-penn-ill-showdown-prices-20261105", withExtension: "json"))
        let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        return try records.map { record in
            let salary = try #require(record["salary"] as? Int)
            var player = DFSPlayer(id: try #require(record["id"] as? String), name: try #require(record["name"] as? String),
                team: try #require(record["team"] as? String), position: try #require(record["position"] as? String),
                salary: salary, projectedPoints: Double(salary) / 50000 * 6 * 12, gameID: "401913526")
            player.isConfirmedActive = true
            return player
        }
    }

    @Test func reported65350LineupIsRejectedWithoutChangingAnyPrices() {
        let ids = ["andrej", "lueth", "zanoni", "coleman", "vaaks", "tomislav"]
        let prices = ["andrej": 11700, "lueth": 5800, "zanoni": 8000, "coleman": 10600, "vaaks": 11300, "tomislav": 12100]
        #expect(DFSLineupBudget.total(playerIDs: ids, salaries: prices, isSingleGame: true) == 65350)
        #expect(!DFSLineupBudget.isValid(playerIDs: ids, salaries: prices, salaryCap: 50000, lineupSize: 6, isSingleGame: true))
    }

    @Test func captainPremiumIsAppliedOnceAndUnknownPricesCannotPass() {
        let ids = ["a", "b"]
        #expect(DFSLineupBudget.total(playerIDs: ids, salaries: ["a": 10000, "b": 35000], isSingleGame: true) == 50000)
        #expect(DFSLineupBudget.isValid(playerIDs: ids, salaries: ["a": 10000, "b": 35000], salaryCap: 50000, lineupSize: 2, isSingleGame: true))
        // A result record already stores the weighted captain price.
        #expect(DFSLineupBudget.total(playerIDs: ids, salaries: ["a": 15000, "b": 35000], isSingleGame: false) == 50000)
        #expect(DFSLineupBudget.total(playerIDs: ids, salaries: ["a": 10000], isSingleGame: false) == nil)
        #expect(DFSLineupBudget.total(playerIDs: ["a", "a"], salaries: ["a": 10000], isSingleGame: true) == nil)
        #expect(!DFSLineupBudget.isValid(playerIDs: ["a"], salaries: ["a": 10000], salaryCap: 50000, lineupSize: 2, isSingleGame: false))
    }

    @Test func capturedCollegeShowdownAlwaysBuildsCompleteLegalBotsEvenWithTightEligiblePool() async throws {
        let pool = try showdownPool()
        #expect(pool.count >= 25)
        let gen = DFSBotGenerator(sport: "NCAAM", activeTournamentID: "ncaam-20261105-sg-401913526-2000", poolRevision: 1,
            slateGames: [], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        let salaries = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0.salary) })
        let drafts = await Task.detached { (0..<1999).map { _ in gen.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 6, isSingleGame: true) } }.value
        #expect(drafts.count == 1999)
        for ids in drafts {
            #expect(ids.count == 6)
            #expect(DFSLineupBudget.isValid(playerIDs: ids, salaries: salaries, salaryCap: 50000, lineupSize: 6, isSingleGame: true))
        }
    }

    @Test func impossiblePoolNeverEscapesThroughEmergencyOrGolfFallback() async {
        for sport in ["NBA", "NCAAM", "NHL", "PGA", "UFC"] {
            let pool = (0..<6).map { DFSPlayer(id: "\(sport.lowercased())-\($0)", name: "Player \($0)", team: "TEAM", position: "UTIL", salary: 15000, projectedPoints: 30) }
            let gen = DFSBotGenerator(sport: sport, activeTournamentID: nil, poolRevision: 1, slateGames: [], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
            let ids = await Task.detached { gen.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 6, isSingleGame: sport != "PGA") }.value
            #expect(ids.isEmpty)
        }
    }
}
private final class BudgetFixtureBundle: NSObject {}
