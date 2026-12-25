import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct NFLBotDepthTests {
    private func chart(_ team: String) throws -> NFLDFSDepthChart {
        let url = try #require(Bundle(for: NFLDepthFixtureBundle.self).url(forResource: "nfl-depth-\(team)", withExtension: "json"))
        return try #require(NFLDFSDepthChart.parse(Data(contentsOf: url)))
    }

    private func player(_ id: String, team: String = "NE", position: String = "QB", salary: Int = 6100, rank: Int? = nil, injury: String? = nil) -> DFSPlayer {
        var p = DFSPlayer(id: id, name: id, team: team, position: position, salary: salary, projectedPoints: 15,
                          gameID: "game", injuryStatus: injury)
        p.nflDepthRank = rank
        return p
    }

    @Test func parsesActualPatriotsRolesAndMergesReceiverRows() throws {
        let ranks = try chart("17").ranks(excludingUnavailable: false)
        #expect(ranks["nfl-4431452"] == 1) // Maye
        #expect(ranks["nfl-4240391"] == 2) // DeVito
        #expect(ranks["nfl-4047646"] == 1) // Brown, WR1 starter
        #expect(ranks["nfl-4361432"] == 2) // Doubs, WR2 starter
        #expect(ranks["nfl-4427095"] == 3) // Douglas, WR3 starter
        #expect(ranks["nfl-2991662"] == 4) // Hollins backs up WR1
    }

    @Test func pregameAbsencesPromoteRolesButLiveInjuriesDoNotChangeDepthOrder() throws {
        let ne = try chart("17").ranks(excludingUnavailable: true)
        #expect(ne["nfl-4432710"] == nil) // Henderson ruled out
        #expect(ne["nfl-4431431"] == 2)   // Kiner moves to RB2
        #expect(ne["nfl-4676889"] == nil) // Montgomery on IR
        let sea = try chart("26")
        #expect(sea.ranks(excludingUnavailable: false)["nfl-3912547"] == 1) // Darnold
        #expect(sea.ranks(excludingUnavailable: false)["nfl-3924327"] == 2) // Lock
        #expect(sea.ranks(excludingUnavailable: true)["nfl-3924327"] == 1)  // if known out BEFORE lock
    }

    @Test func salaryListingsCannotMakeBackupsOrIRPlayersEligible() {
        #expect(!NFLDFSBotPolicy.isEligible(player("devito", salary: 12000, rank: 2)))
        #expect(!NFLDFSBotPolicy.isEligible(player("montgomery", position: "RB", rank: 1, injury: "IR")))
        #expect(!NFLDFSBotPolicy.isEligible(player("unknown", salary: 12000)))
        #expect(!NFLDFSBotPolicy.isEligible(player("third-rb", position: "RB", rank: 3)))
        #expect(NFLDFSBotPolicy.isEligible(player("starter", rank: 1)))
    }

    @Test func pricedKickersAreEligibleWithoutADepthRank() {
        #expect(NFLDFSBotPolicy.isEligible(player("kicker", position: "K", salary: 4800)))
        #expect(!NFLDFSBotPolicy.isEligible(player("hurt-kicker", position: "K", salary: 4800, injury: "O")))
    }

    private var pool: [DFSPlayer] {
        ["NE", "SEA"].flatMap { team in
            [player("\(team)-starter", team: team, salary: 8800, rank: 1),
             player("\(team)-backup", team: team, salary: 10000, rank: 2),
             player("\(team)-rb1", team: team, position: "RB", salary: 8200, rank: 1),
             player("\(team)-rb2", team: team, position: "RB", rank: 2),
             player("\(team)-rb3", team: team, position: "RB", rank: 3),
             player("\(team)-ir", team: team, position: "RB", rank: 1, injury: "IR"),
             player("\(team)-wr1", team: team, position: "WR", salary: 11100, rank: 1),
             player("\(team)-wr2", team: team, position: "WR", salary: 7600, rank: 2),
             player("\(team)-wr3", team: team, position: "WR", rank: 3),
             player("\(team)-wr4", team: team, position: "WR", rank: 4),
             player("\(team)-te1", team: team, position: "TE", salary: 7100, rank: 1),
             player("\(team)-te2", team: team, position: "TE", rank: 2),
             player("\(team)-dst", team: team, position: "DST", rank: 0)]
        }
    }

    private func generator() -> DFSBotGenerator {
        DFSBotGenerator(sport: "NFL", activeTournamentID: "nfl-20260909-sg-game-2000", poolRevision: 1,
                        slateGames: [DFSSlateGame(id: "game", awayTeam: "NE", homeTeam: "SEA", startTime: ISO8601DateFormatter().date(from: "2026-09-10T00:20:00Z")!)],
                        startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
    }

    @Test func fullShowdownFieldNeverReintroducesBackupsThroughUpgradesOrFallbacks() async {
        let input = pool
        let gen = generator()
        let lineups = await Task.detached {
            (0..<2000).map { _ in gen.generateBotLineup(from: input, salaryCap: 50000, lineupSize: 6, isSingleGame: true) }
        }.value
        let byID = Dictionary(uniqueKeysWithValues: input.map { ($0.id, $0) })
        for ids in lineups {
            #expect(ids.count == 6 && Set(ids).count == 6)
            let picks = ids.compactMap { byID[$0] }
            #expect(picks.allSatisfy(NFLDFSBotPolicy.isEligible))
            let spent = picks.enumerated().reduce(0) { $0 + Int(Double($1.element.salary) * ($1.offset == 0 ? 1.5 : 1)) }
            #expect(spent <= 50000)
        }
    }

    @Test func missingDepthCannotFallBackToRandomPricedPlayers() {
        let unknown = pool.map { p in var copy = p; copy.nflDepthRank = nil; return copy }
        #expect(generator().generateBotLineup(from: unknown, salaryCap: 50000, lineupSize: 6, isSingleGame: true).isEmpty)
    }

    @Test func showdownSalaryConversionPreservesDepthRoles() throws {
        let game = DFSSlateGame(id: "game", awayTeam: "NE", homeTeam: "SEA",
                               startTime: ISO8601DateFormatter().date(from: "2026-09-10T00:20:00Z")!)
        for singleGameOnly in [false, true] {
            let slate = buildMultiTournamentSlate(baseID: "nfl-20260909", league: "NFL", mainSalaryCap: 50000,
                                                  mainLineupSize: 9, mainRosterSlots: nil, isSingleGameSlate: singleGameOnly,
                                                  includedGames: [game], mainPlayers: pool)
            let converted = try #require(slate.singleGamePlayers[game.id])
            #expect(converted.first { $0.id == "NE-backup" }?.nflDepthRank == 2)
            #expect(converted.first { $0.id == "NE-starter" }?.nflDepthRank == 1)
        }
    }

    @Test func preseasonRetainsItsSeparateRotationRules() {
        let august = ISO8601DateFormatter().date(from: "2026-08-20T23:00:00Z")!
        #expect(!NFLDFSBotPolicy.isRegularSeason(on: august))
    }

    @Test func slateScratchPromotesTheBackupQB() {
        // ESPN's chart still listed Mayfield QB1; DK's board had him OUT.
        let pool = [
            player("mayfield", team: "TB", rank: 1, injury: "O"),
            player("daniels", team: "TB", rank: 2),
            player("stick", team: "TB", rank: 3),
            player("prescott", team: "DAL", rank: 1),
        ]
        let promoted = NFLDFSBotPolicy.promotingPastUnavailable(pool)
        let eligible = Set(promoted.filter(NFLDFSBotPolicy.isEligible).map(\.id))
        #expect(eligible == ["daniels", "prescott"])
        #expect(promoted.first { $0.id == "stick" }?.nflDepthRank == 2)
    }

    @Test func announcementCanOverrideAStaleChartWithoutPromotingUnpricedPlayers() {
        let game = generator().slateGames[0]
        let now = game.startTime.addingTimeInterval(-60)
        let input = [player("old", rank: 1), player("new", rank: 0), player("reserve", rank: 3),
                     player("other", team: "SEA", rank: 1)]
        func roles(_ signal: DFSPregameSignal) -> [DFSPlayer] {
            DFSPregameProjection.applying(to: input, signals: ["new": signal], games: [game], sport: "NFL", now: now)
        }
        let starter = DFSPregameSignal(projection: 16, out: false, starter: true, battingOrder: nil,
            observedAt: now, gameID: game.id, sources: ["espn-role-announcement"])
        #expect(roles(starter).map(\.nflDepthRank) == [2, 1, 4, 1])
        #expect(roles(starter).filter(NFLDFSBotPolicy.isEligible).map(\.id) == ["new", "other"])
        let late = DFSPregameSignal(projection: 16, out: false, starter: true, battingOrder: nil,
            observedAt: game.startTime, gameID: game.id, sources: ["late"])
        #expect(roles(late).map(\.nflDepthRank) == [1, 0, 3, 1])
        let out = DFSPregameSignal(projection: 0, out: true, starter: true, battingOrder: nil,
            observedAt: now, gameID: game.id, sources: ["conflicting"])
        #expect(roles(out).filter(NFLDFSBotPolicy.isEligible).map(\.id) == ["old", "other"])
        #expect(NFLDFSBotPolicy.promotingPastUnavailable([player("only", rank: 2)]).filter(NFLDFSBotPolicy.isEligible).isEmpty)
        let live = [player("hurt", rank: 1, injury: "O"), player("bench", rank: 2)]
        #expect(NFLDFSBotPolicy.promotingPastUnavailable(live, pregameScratches: []).last?.nflDepthRank == 2)
    }

    @Test func freshDepthIsScopedToTheGameAndQuestionableIsNotHealthy() throws {
        let game = generator().slateGames[0]
        let now = game.startTime.addingTimeInterval(-60)
        let input = [player("new", position: "RB", rank: 3)]
        let json = """
        {"projection":3.2,"starter":false,"out":false,"questionable":true,"nfl_depth_rank":1,
         "observed_at":"2026-09-10T00:00:00Z","game_id":"game","sources":["espn-depth"]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let signal = try decoder.decode(DFSPregameSignal.self, from: Data(json.utf8))
        let adjusted = DFSPregameProjection.applying(to: input, signals: ["new": signal], games: [game], sport: "NFL", now: now)
        #expect(adjusted[0].nflDepthRank == 1 && adjusted[0].injuryStatus == "Q")
        #expect(NFLDFSBotPolicy.roleFloor(adjusted[0], isSingleGame: true) == nil)
        #expect(input[0].nflDepthRank == 3 && input[0].injuryStatus == nil)
        #expect(DFSPregameProjection.applying(to: input, signals: ["new": signal], games: [], sport: "NFL", now: now)[0].nflDepthRank == 3)
    }

    @Test func lowAveragesCannotEraseHealthyStartersFromADeepShowdown() async {
        // Enough premium alternatives to trigger both the confirmed pool
        // and the six-point trim. No injured predecessor needs to be priced.
        let prices = ["NE-rb1": 7600, "SEA-wr1": 3800, "SEA-te1": 3400]
        let input = pool.map { p -> DFSPlayer in
            guard let salary = prices[p.id] else { return p }
            return DFSPlayer(id: p.id, name: p.name, team: p.team, position: p.position, salary: salary,
                projectedPoints: 0.5, gameID: p.gameID, isConfirmedActive: false, nflDepthRank: 1)
        }.filter { !$0.id.hasSuffix("-ir") } + [player("NE-K", position: "K"), player("SEA-K", team: "SEA", position: "K")]
        let gen = generator()
        let field = await Task.detached {
            (0..<600).map { _ in gen.generateBotLineup(from: input, salaryCap: 50000, lineupSize: 6,
                rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true) }
        }.value
        #expect(field.allSatisfy { $0.count == 6 })
        for id in prices.keys { #expect(field.contains { $0.contains(id) }) }
        #expect(!field.joined().contains { $0.hasSuffix("-backup") || $0.hasSuffix("-rb3") })
    }

}

private final class NFLDepthFixtureBundle: NSObject {
}
