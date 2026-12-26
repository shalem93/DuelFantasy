import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSOptimalLineupTests {
    private func player(_ name: String, _ position: String, _ salary: Int, _ game: String = "live") -> DFSPlayer {
        DFSPlayer(id: name, name: name, team: "GS", position: position, salary: salary,
                  projectedPoints: 999, gameID: game)
    }

    @Test func liveNBAUsesTheWholeScopedBoardAndReactsToScores() async throws {
        let vm = DFSViewModel(sport: "NBA")
        let tid = "nba-20261225-2000"
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-25T20:00:00Z"))
        vm.slateGames = ["live", "final", "other", "later"].map {
            DFSSlateGame(id: $0, awayTeam: "GS", homeTeam: "DEN", startTime: start,
                         state: $0 == "final" ? "post" : ($0 == "later" ? "pre" : "in"))
        }
        vm.tournaments = [DFSTournament(id: tid, title: "NBA Grand Tournament", league: "NBA", entryCount: 2000,
            lineupSize: 8, salaryCap: 50000, rosterSlots: NBARosterSlots.classic, windowGameIDs: ["live", "final", "later"])]
        vm.activeTournamentID = tid
        vm.enteredTournamentIDs = [tid]
        vm.players = [player("Point", "PG", 6000), player("Shooter", "SG", 6000, "final"),
                      player("Wing", "SF", 6000), player("Power", "PF", 6000),
                      player("Big", "C", 6000), player("Combo", "PG/SG", 6000),
                      player("Swing", "SF/PF", 6000), player("Utility", "C", 6000),
                      player("Star", "PG", 12000), player("Outside", "PG", 3000, "other"),
                      player("Future", "PF", 3000, "later"), player("NoStats", "SG", 3500)]
        vm.tournamentPlayerSalaries[tid] = ["Star": 8000]
        vm.selectedPlayerIDs = ["Utility"]
        vm.liveGameInfo["later"] = DFSGameLiveInfo(id: "later", awayTeam: "GS", homeTeam: "DEN",
            awayScore: 0, homeScore: 0, clock: "", period: 0, state: "pre")
        vm.livePlayerPoints = ["Point": 20, "Shooter": 30, "Wing": 29, "Power": 21, "Big": 33, "Combo": 27,
                               "Swing": 22, "Utility": 12, "Star": 0, "Outside": 100, "Future": 100]
        vm.livePlayerPointsSlatePrefix = "nba-20261224"
        #expect(vm.optimalLineupInput(for: tid) == nil)
        vm.livePlayerPointsSlatePrefix = "nba-20261225"
        #expect(vm.optimalLineupInput(for: tid + "-i2") == nil)
        let input = try #require(vm.optimalLineupInput(for: tid))
        #expect(input.candidates.count == 9)
        let initial = await DFSOptimalLineup.solve(input)
        #expect(initial?.points == 194)
        vm.livePlayerPoints["Star"] = 51.25
        let updated = try #require(vm.optimalLineupInput(for: tid))
        #expect(input != updated)
        let result = await DFSOptimalLineup.solve(updated)
        let best = try #require(result)
        #expect(best.points == 233.25)
        #expect(best.salary == 50000)
        #expect(best.picks.map(\.slot) == NBARosterSlots.classic)
        #expect(Set(best.picks.map(\.id)).count == 8)
        #expect(best.picks.allSatisfy { NBARosterSlots.fits($0.player.position, slot: $0.slot) })
        #expect(vm.selectedPlayerIDs == ["Utility"])
        #expect(vm.leaderboardEntries.isEmpty)
    }

    @Test func restoredClassicCannotUseEightGuardsOrFutureScores() async throws {
        let vm = DFSViewModel(sport: "NBA")
        let tid = "nba-20261225-2000"
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-25T20:00:00Z"))
        vm.slateGames = ["live", "later"].map {
            DFSSlateGame(id: $0, awayTeam: "GS", homeTeam: "DEN", startTime: start, state: $0 == "later" ? "pre" : "in")
        }
        vm.tournaments = [DFSTournament(id: tid, title: "NBA Contest", league: "NBA", entryCount: 2000,
                                      lineupSize: 8, salaryCap: 50000)]
        vm.activeTournamentID = tid
        vm.players = "ABCDEFGH".map { player("Guard " + String($0), "PG/SG", 5000) }
        vm.players.append(player("Center", "C", 5000, "later"))
        vm.livePlayerPointsSlatePrefix = "nba-20261225"
        vm.livePlayerPoints = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, 25.0) })
        let input = try #require(vm.optimalLineupInput(for: tid))
        #expect(input.slots == NBARosterSlots.classic)
        #expect(input.candidates.count == 8)
        let result = await DFSOptimalLineup.solve(input)
        #expect(result == nil)
    }

    @Test func singleGameMakesTheBestAffordablePlayerMVP() async throws {
        let vm = DFSViewModel(sport: "NFL")
        let tid = "nfl-20261225-sg-live-2000"
        vm.tournaments = [DFSTournament(id: tid, title: "Single game", league: "NFL", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"],
            isSingleGame: true, tournamentType: .singleGame, gameID: "live")]
        vm.activeTournamentID = tid
        vm.singleGamePlayers["live"] = [player("Passer", "QB", 12000), player("Back", "RB", 8000),
            player("Wide", "WR", 7500), player("End", "TE", 6500), player("Kick", "K", 6000), player("Defense", "DST", 6000)]
        vm.livePlayerPointsSlatePrefix = "nfl-20261225"
        vm.livePlayerPoints = ["Passer": 30, "Back": 28, "Wide": 15, "End": 8, "Kick": 4, "Defense": -2]
        let input = try #require(vm.optimalLineupInput(for: tid))
        let result = await DFSOptimalLineup.solve(input)
        let best = try #require(result)
        #expect(best.picks.first?.id == "Back")
        #expect(best.picks.first?.points == 42)
        #expect(best.picks.first?.salary == 12000)
        #expect(best.salary == 50000)
        #expect(best.points == 97)
        #expect(Set(best.picks.map(\.id)).count == 6)
    }

    @Test func matchesExhaustiveSearchEvenWhenSlotsOverlapAndTheCapBinds() async {
        let pool: [DFSOptimalLineup.Candidate] = [
            .init(player: player("Alpha", "PG/SG", 8000), points: 46, eligible: 0b111),
            .init(player: player("Beta", "PG", 7100), points: 45, eligible: 0b101),
            .init(player: player("Gamma", "SG", 6000), points: 20, eligible: 0b110),
            .init(player: player("Delta", "SG", 3900), points: 18, eligible: 0b110),
            .init(player: player("Echo", "C", 3200), points: 19, eligible: 0b100),
            .init(player: player("Foxtrot", "C", 3100), points: 19, eligible: 0b100)
        ]
        for cap in stride(from: 13000, through: 22000, by: 100) {
            var maxScore: Double?
            for first in pool where first.eligible & 1 != 0 {
                for second in pool where second.eligible & 2 != 0 && first != second {
                    for last in pool where last != first && last != second {
                        if first.player.salary + second.player.salary + last.player.salary <= cap {
                            maxScore = max(maxScore ?? -.infinity, first.points + second.points + last.points)
                        }
                    }
                }
            }
            let result = await DFSOptimalLineup.solve(.init(tournamentID: "test", slots: ["PG", "SG", "UTIL"],
                salaryCap: cap, isSingleGame: false, candidates: pool))
            #expect(result?.points == maxScore)
        }
    }
}
