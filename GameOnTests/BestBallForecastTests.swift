import Foundation
import Testing
@testable import DuelFantasy

struct BestBallForecastTests {
    func game(_ state: String = "pre", period: Int = 0, clock: String = "", detail: String = "") -> BBMatchupFixture {
        .init(id: "g", team: "LAR", opponent: "SF", home: true, start: Date(), state: state,
              period: period, clock: clock, detail: detail, teamScore: 17, opponentScore: 10)
    }

    @Test func footballStatLinesExplainEarnedPoints() {
        let text = BestBallMatchupStats.summary(sport: "NFL", position: "RB", stats: ["CAR": 16, "RYDS": 99, "RTD": 1, "REC": 2, "TGT": 2, "RECYDS": 22, "FUM": 1])
        #expect(text == "16 CAR, 99 YD, 1 TD · 2/2 REC, 22 YD · 1 FUM LOST")
        #expect(BestBallMatchupStats.summary(sport: "NFL", position: "QB", stats: ["CMP": 27, "PATT": 40, "PYDS": 288, "PTD": 1, "INT": 2, "CAR": 1, "RYDS": -1]) == "27/40 CMP, 288 PASS YD, 1 TD, 2 INT · 1 CAR, -1 YD")
        #expect(BestBallMatchupStats.summary(sport: "NFL", position: "WR", stats: ["REC": 0, "RECYDS": 0]) == "0 REC, 0 YD")
        #expect(BestBallMatchupStats.summary(sport: "NFL", position: "WR", stats: ["_ST": 1]) == nil)
        #expect(BestBallMatchupStats.summary(sport: "NBA", position: "PG", stats: ["PTS": 22, "REB": 7, "AST": 10, "STL": 2, "BLK": 0]) == "22 PTS · 7 REB · 10 AST · 2 STL · 0 BLK")
    }

    @Test func regulationForecastNeverDoubleCountsActualPoints() {
        #expect(BestBallForecast.player(baseline: 20, actual: nil, games: [game()], sport: "NFL")?.expectedTotal == 20)
        let live = BestBallForecast.player(baseline: 20, actual: 14, games: [game("in", period: 2, clock: "0:00")], sport: "NFL")
        #expect(live?.expectedTotal == 24)
        #expect(live?.label == "Live est.")
        let final = BestBallForecast.player(baseline: 20, actual: -2, games: [game("post")], sport: "NFL")
        #expect(final?.expectedTotal == -2)
        #expect(final?.displayed == 20) // Pregame comparison under the actual final score.
        #expect(final?.isFinal == true)
        #expect(BestBallForecast.player(baseline: 20, actual: 14, games: [game("in", period: 5, clock: "5:00")], sport: "NFL")?.expectedTotal == 14)
    }

    @Test func nbaWeeklyForecastUsesRemainingGamesAndClock() {
        let games = [game("post"), game("post"), game("in", period: 2, clock: "0:00"), game()]
        let value = BestBallForecast.player(baseline: 40, actual: 100, games: games, sport: "NBA")
        #expect(value?.pregame == 160)
        #expect(value?.expectedTotal == 160) // 100 earned + 20 remaining today + 40 next game.
    }

    @Test func unavailableDataDoesNotBecomeAZeroForecast() {
        #expect(BestBallForecast.player(baseline: nil, actual: 0, games: [game()], sport: "NFL") == nil)
        #expect(BestBallForecast.player(baseline: 20, actual: nil, games: [], sport: "NFL") == nil)
        #expect(BestBallForecast.player(baseline: 20, actual: nil, games: [game("post")], sport: "NFL") == nil)
        #expect(BestBallForecast.player(baseline: 20, actual: nil, games: [game("in", period: 1, clock: "10:00")], sport: "NFL") == nil)
        #expect(BestBallForecast.player(baseline: 20, actual: 1, games: [game("in", period: 2, clock: "")], sport: "NFL") == nil)
        #expect(BestBallForecast.player(baseline: 20, actual: 0, games: [game(detail: "Postponed")], sport: "NFL") == nil)
        #expect(game("in", period: 4, clock: "Q4 2:00").status(sport: "NFL") == "Q4 2:00 17-10")
    }

    @Test func forecastsUseLeagueScoringWithoutAwardingAverageStatBonuses() {
        let football: [String: Double] = ["pass_yd": 300, "pass_td": 2, "pass_int": 1, "rush_yd": 10, "rec": 1, "rec_yd": 10, "fum_lost": 1]
        #expect(BestBallForecast.nflPoints(football, dk: false) == 20)
        #expect(BestBallForecast.nflPoints(football, dk: true) == 21)
        let basketball: [String: Double] = ["0": 20, "6": 10, "3": 10, "2": 1, "1": 1, "11": 2, "17": 2]
        #expect(BestBallForecast.nbaPoints(basketball, dk: false) == 51)
        #expect(BestBallForecast.nbaPoints(basketball, dk: true) == 51.5)
    }

    @Test func providerRejectsOtherWeeksAndUsesRawStats() throws {
        let data = Data(#"[{"season":"2026","week":7,"season_type":"regular","team":"LAR","player":{"first_name":"Kyren","last_name":"Williams","position":"RB"},"stats":{"gp":1,"rush_yd":99,"rush_td":1,"rec":2,"rec_yd":22,"pts_ppr":999}}]"#.utf8)
        let table = try #require(BestBallForecastProvider.parseNFL(data, season: 2026, week: 7, dk: false))
        #expect(table.rows.count == 1)
        #expect(abs(table.rows[0].points - 20.1) < 0.001)
        #expect(BestBallForecastProvider.parseNFL(data, season: 2026, week: 8, dk: false)?.rows.isEmpty == true)
        #expect(BestBallForecastProvider.parseNFL(data, season: 2025, week: 7, dk: false)?.rows.isEmpty == true)
        let nba = Data(#"{"players":[{"player":{"id":123,"fullName":"Test Player","stats":[{"seasonId":2027,"statSourceId":1,"statSplitTypeId":0,"averageStats":{"0":20,"6":10}}]}}]}"#.utf8)
        #expect(BestBallForecastProvider.parseNBA(nba, season: 2027, dk: true)?.rows.first?.points == 32.5)
        #expect(BestBallForecastProvider.parseNBA(nba, season: 2026, dk: true)?.rows.isEmpty == true)
    }

    @Test func schedulePreservesBothSidesAndRejectsIncompleteGames() throws {
        let data = Data(#"{"events":[{"id":"game","date":"2026-10-26T20:00:00.000Z","competitions":[{"status":{"type":{"state":"in"},"period":3,"displayClock":"1:36"},"competitors":[{"homeAway":"home","team":{"abbreviation":"LAR"},"score":"17"},{"homeAway":"away","team":{"abbreviation":"SF"},"score":"20"}]}]}]}"#.utf8)
        let games = try #require(BestBallForecastProvider.parseFixtures(data))
        #expect(games.count == 2)
        #expect(games[0].matchup == "vs SF" && games[1].matchup == "@ LAR")
        #expect(games[0].status(sport: "NFL") == "Q3 1:36 17-20")
        #expect(games[1].status(sport: "NFL") == "Q3 1:36 20-17")
        #expect(BestBallForecastProvider.parseFixtures(Data(#"{"events":[{"id":"missing-game"}]}"#.utf8)) == nil)
        #expect(BestBallForecastProvider.parseFixtures(Data(#"{"events":[]}"#.utf8)) == [])
    }

    @Test func displayOnlyFootballCountsDoNotChangeScoring() throws {
        func line(_ category: String, _ labels: [String], _ stats: [String]) -> [String: Any] {
            ["name": category, "labels": labels, "athletes": [["athlete": ["id": "1"], "stats": stats]]]
        }
        let json: [String: Any] = ["boxscore": ["players": [["statistics": [
            line("passing", ["C/ATT", "YDS", "TD", "INT"], ["27/40", "288", "1", "2"]),
            line("rushing", ["CAR", "YDS", "TD"], ["2", "5", "0"]),
            line("receiving", ["REC", "YDS", "TD", "TGTS"], ["2", "22", "0", "3"])
        ]]]]]
        let row = try #require(ESPNBestBallWeeklyScoringProvider.parseFootballSummaryEntries(json: json, prefix: "nfl-", restrictTo: nil).first)
        #expect(row.lookup["CMP"] == 27 && row.lookup["PATT"] == 40 && row.lookup["TGT"] == 3)
        #expect(abs(row.fpts - 18.22) < 0.001)
    }
}

@Suite(.serialized) @MainActor
struct BestBallForecastScopeTests {
    @Test func forecastsStayInTheSelectedLeagueAndWeekAndOptimizeStarters() {
        let vm = BestBallMatchupTests.viewModel()
        let league = BestBallMatchupTests.league()
        let picks = [("qb1", "QB", 20.0), ("qb2", "QB", 15.0)].enumerated().map { index, value in
            BestBallPick(id: value.0, leagueID: league.id, memberID: "a", pickNumber: index + 1, round: 1,
                         playerID: value.0, playerName: value.0, playerTeam: "LAR", playerPosition: value.1, pickedAt: .distantPast)
        }
        vm.draftState = BestBallDraftState(league: league, members: vm.currentMembers, picks: picks, availablePlayers: [])
        vm.matchupFixtures = [BestBallForecastTests().game()]
        vm.matchupProjections = ["qb1": 20, "qb2": 15]
        vm.matchupPresentationKey = vm.matchupContextKey
        #expect(vm.teamForecast(memberID: "a", week: 1)?.points == 20) // One QB slot; bench excluded.
        #expect(vm.playerForecast(picks[0], memberID: "a", week: 1)?.displayed == 20)
        vm.selectedWeek = 2
        #expect(vm.playerForecast(picks[0], memberID: "a", week: 2) == nil)
        #expect(vm.teamForecast(memberID: "a", week: 1) == nil)
        vm.selectedWeek = 1
        vm.currentLeague = nil
        #expect(vm.playerForecast(picks[0], memberID: "a", week: 1) == nil)
    }
}

@Suite(.serialized) @MainActor
struct BestBallLiveCompletenessTests {
    @Test func partialScoreboardsAndMissingBoxesAreNotCompleteLiveTotals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MatchupPartialFeedProtocol.self]
        let provider = ESPNBestBallWeeklyScoringProvider(session: URLSession(configuration: config))
        let date = ISO8601DateFormatter().date(from: "2026-10-26T12:00:00Z")!
        for mode in ["missing-board", "missing-box", "valid"] {
            MatchupPartialFeedProtocol.mode = mode
            let result = try await provider.fetchWeeklyAllPlayerStats(sport: "NBA", weekStartDate: date, weekEndDate: date)
            #expect(result.isComplete == (mode == "valid"))
            if mode == "valid" { #expect(result.playerPoints["nba-1"] == 31.9) }
        }
    }
}

private final class MatchupPartialFeedProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var mode = "valid"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let board = request.url!.path.hasSuffix("scoreboard")
        let payload: String
        if board {
            payload = Self.mode == "missing-board" ? "{}" : #"{"events":[{"id":"g","status":{"type":{"state":"in"}}}]}"#
        } else {
            payload = Self.mode == "missing-box" ? "{}" : #"{"boxscore":{"players":[{"statistics":[{"labels":["PTS","REB","AST","STL","BLK","TO"],"athletes":[{"athlete":{"id":"1"},"stats":["20","7","3","0","0","1"]}]}]}]}}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
