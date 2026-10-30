import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSGameSummaryTests {
    private func info(_ id: String = "game", sport: String? = "nhl", state: String = "in", clock: String = "2:56", period: Int = 3,
                      away: Int = 2, home: Int = 3, half: String? = nil, postponed: Bool = false) -> DFSGameLiveInfo {
        .init(id: id, awayTeam: "VAN", homeTeam: "SJ", awayScore: away, homeScore: home,
              clock: clock, period: period, state: state, inningHalf: half, sportType: sport, isPostponed: postponed)
    }
    private func tournament(_ gameID: String? = "game", single: Bool = true) -> DFSTournament {
        .init(id: "nhl-20261029-sg-game-2000-i2", title: "VAN @ SJ", league: "NHL", entryCount: 2000,
              lineupSize: 6, salaryCap: 50000, isSingleGame: single, tournamentType: single ? .singleGame : .main, gameID: gameID)
    }

    @Test func hockeyScoreboardIncludesBothTeamsAndTheActualClock() throws {
        let summary = try #require(DFSGameSummary(info: info(), game: nil))
        #expect(summary.scoreboard == "VAN 2 – SJ 3")
        #expect(summary.status == "P3 2:56")
        let home = try #require(DFSGameSummary(info: info(), game: nil, team: "SJ"))
        #expect(home.statusAndScore == "P3 2:56 3-2")
        #expect(home.matchup == "SJ vs VAN")
        let away = try #require(DFSGameSummary(info: info(), game: nil, team: "VAN"))
        #expect(away.statusAndScore == "P3 2:56 2-3")
        #expect(away.matchup == "VAN @ SJ")
    }

    @Test func sportsKeepTheirOwnClockFormats() throws {
        #expect(try #require(DFSGameSummary(info: info(sport: nil, period: 4), game: nil)).status == "Q4 2:56")
        #expect(try #require(DFSGameSummary(info: info(period: 4), game: nil)).status == "OT 2:56")
        #expect(try #require(DFSGameSummary(info: info(sport: nil, clock: "", period: 8, half: "Top"), game: nil)).status == "Top 8th")
        #expect(try #require(DFSGameSummary(info: info(sport: "soccer", clock: "67'", period: 2), game: nil)).status == "2H 67'")
    }

    @Test func upcomingFinalPostponedAndMissingScoresStayAccurate() throws {
        let game = DFSSlateGame(id: "game", awayTeam: "VAN", homeTeam: "SJ", startTime: Date(timeIntervalSince1970: 1793325600))
        let upcoming = try #require(DFSGameSummary(info: info(state: "pre"), game: game))
        #expect(upcoming.score == nil && upcoming.scoreboard == "VAN @ SJ")
        #expect(upcoming.status.contains(":"))
        let final = try #require(DFSGameSummary(info: info(state: "post"), game: game, team: "SJ"))
        #expect(final.statusAndScore == "Final W 3-2")
        #expect(final.scoreboard == "VAN 2 – SJ 3")
        let postponed = try #require(DFSGameSummary(info: info(postponed: true), game: game))
        #expect(postponed.status == "PPD" && postponed.score == nil)
        let placeholder = try #require(DFSGameSummary(info: info(state: "post", clock: "Final", away: 0, home: 0), game: nil))
        #expect(placeholder.status == "Final" && placeholder.score == nil)
        // A real zero-zero game remains a valid score.
        #expect(try #require(DFSGameSummary(info: info(away: 0, home: 0), game: nil)).score == "0-0")
        #expect(DFSGameSummary(info: nil, game: nil) == nil)
    }

    @Test func singleGameCardsUseTheirOwnEventIncludingRestoredInstances() throws {
        let vm = DFSViewModel(sport: "NHL")
        vm.liveGameInfo = ["game": info(), "other": info("other", away: 9, home: 8)]
        #expect(vm.activeContestSnapshot(tournament: tournament(), lineupNumber: 1).game?.scoreboard == "VAN 2 – SJ 3")
        #expect(vm.activeContestSnapshot(tournament: tournament(nil), lineupNumber: 2).game?.status == "P3 2:56")
        #expect(vm.gameSummary(for: tournament("other"))?.scoreboard == "VAN 9 – SJ 8")
        #expect(vm.gameSummary(for: tournament("missing")) == nil)
        #expect(vm.gameSummary(for: tournament(single: false)) == nil)
        vm.liveGameInfo["game"] = info(clock: "1:12", away: 2, home: 4)
        #expect(vm.activeContestSnapshot(tournament: tournament(), lineupNumber: 1).game?.scoreboard == "VAN 2 – SJ 4")
        #expect(vm.gameSummary(for: tournament())?.status == "P3 1:12")
    }

    @Test func mainSlatePlayersResolveDifferentGamesAndFallbackToTheirStatsClock() throws {
        let vm = DFSViewModel(sport: "NBA")
        let one = DFSPlayer(id: "nba-1", name: "One", team: "SJ", position: "G", salary: 8000, projectedPoints: 30, gameID: "game")
        let two = DFSPlayer(id: "nba-2", name: "Two", team: "VAN", position: "C", salary: 6000, projectedPoints: 20, gameID: "other")
        vm.liveGameInfo = ["game": info(sport: nil, clock: "5:00", away: 90, home: 95), "other": info("other", sport: nil, state: "post", away: 110, home: 105)]
        #expect(vm.gameSummary(for: one)?.statusAndScore == "Q3 5:00 95-90")
        #expect(vm.gameSummary(for: two)?.statusAndScore == "Final W 110-105")
        vm.liveGameInfo = [:]
        var stats = DFSPlayerLiveStats(name: "One", points: 0, rebounds: 0, assists: 0, steals: 0, blocks: 0,
            turnovers: 0, minutes: "", fgm: 0, fga: 0, threePM: 0, threePA: 0, ftm: 0, fta: 0,
            fantasyPoints: 0, gameStatus: "Q3 5:00", gameFinal: false)
        stats.gameID = "game"; vm.livePlayerStats[one.id] = stats
        #expect(vm.gameSummary(for: one)?.status == "Q3 5:00")
        #expect(vm.gameSummary(for: one)?.score == nil)
        #expect(vm.gameSummary(for: two) == nil)
        stats.gameID = "old-game"; vm.livePlayerStats[one.id] = stats
        #expect(vm.gameSummary(for: one) == nil)
    }

    @Test func mismatchedEventsAndNonTeamSportsDoNotInventScores() throws {
        let other = DFSSlateGame(id: "other", awayTeam: "NY", homeTeam: "LA", startTime: .now)
        let summary = try #require(DFSGameSummary(info: info(), game: other))
        #expect(summary.score == nil && summary.scoreboard == "NY @ LA")
        for sport in ["PGA", "NASCAR", "UFC"] {
            let vm = DFSViewModel(sport: sport); vm.liveGameInfo["game"] = info()
            #expect(vm.gameSummary(for: tournament()) == nil)
        }
    }
}
